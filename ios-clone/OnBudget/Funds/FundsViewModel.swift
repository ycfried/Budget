import Foundation
import SwiftUI
import OnBudgetKit

/// Where Take Money Out sends the money (owner, Dec 6, 2026 —
/// "Make it go back to the spending or to pay off debt.. both
/// options would be nice.."): back to this week's Spending, or
/// toward the carried debt. The sheet defaults to Spending, so
/// the Remove button always works without a prior choice.
public enum FundReturnDestination: Hashable {
    case spending
    case debt
}


/// One targeted post-mutation reload (owner, Dec 15, 2026 —
/// load only what is necessary): the exact set of load groups a
/// mutation can have changed, instead of the full `refresh()`
/// (whole-history transactions + every card, ~31 requests plus
/// transaction pages on the Funds instance). Each bit is one
/// existing load (or one slice of a bundled load — allowance,
/// debt and charity split into their parts below); a mutation
/// names only the bits its RPC can move, so the figures it
/// touched reload from the server exactly as before and every
/// other figure keeps its last-known value. Week math is
/// unchanged: mutations still fire `onWeekMathChanged`, and the
/// recompute pass reloads `afterWeekRecompute` once the stored
/// closes are rewritten. Pull-to-refresh and first entry still
/// run the full `refresh()`.
public struct FundsRefreshScope: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Whole-history transactions (paged — one request per
    /// 1000 rows). Only for mutations that create, delete or
    /// reclassify a transaction row, and the recompute pass
    /// (a Transactions-tab mutation leaves this instance's
    /// history stale; the feeds, purchases count and event-fund
    /// spent all derive from it).
    public static let transactions = FundsRefreshScope(rawValue: 1 << 0)
    /// Fund ledger + surplus releases + shortfall (3 requests).
    public static let fund = FundsRefreshScope(rawValue: 1 << 1)
    /// Top-up history (1 request, paged).
    public static let topups = FundsRefreshScope(rawValue: 1 << 2)
    /// Past savings records (1 request, paged). Legacy ledger —
    /// no current mutation writes it; full refresh only.
    public static let savings = FundsRefreshScope(rawValue: 1 << 3)
    /// Charity income rows + history (2 requests): committed
    /// total and the income feed, reassembled with the cached
    /// charity inputs (see `loadCharityParts`).
    public static let charityIncome = FundsRefreshScope(rawValue: 1 << 4)
    /// Charity settings / default rate (1 request).
    public static let charitySettings = FundsRefreshScope(rawValue: 1 << 5)
    /// Verified gift amounts (1 request, paged): Given.
    public static let charityGiven = FundsRefreshScope(rawValue: 1 << 6)
    /// Off-card cash gifts (1 request).
    public static let charityCashGifts = FundsRefreshScope(rawValue: 1 << 7)
    /// Surplus-to-Tzedaka notices (1 request): the surplus
    /// credit a week close can add.
    public static let charitySurplusCredit = FundsRefreshScope(rawValue: 1 << 8)
    /// Reassemble the charity summary from cached inputs and
    /// the current transactions/splits (0 requests) — for
    /// transaction changes that move Pending/Given derivation.
    public static let charityReassemble = FundsRefreshScope(rawValue: 1 << 9)
    /// Split parts (1 request, paged).
    public static let splits = FundsRefreshScope(rawValue: 1 << 10)
    /// Base weekly allowance (1 request).
    public static let allowanceBase = FundsRefreshScope(rawValue: 1 << 11)
    /// Threshold + set-aside amount/mode + surplus destination
    /// (4 requests).
    public static let allowanceSettings = FundsRefreshScope(rawValue: 1 << 12)
    /// compute-week (1 request): this week's Available, debt
    /// balance and payment.
    public static let debtWeek = FundsRefreshScope(rawValue: 1 << 13)
    public static let debtRule = FundsRefreshScope(rawValue: 1 << 14)
    public static let debtPayments = FundsRefreshScope(rawValue: 1 << 15)
    public static let debtAdjustments = FundsRefreshScope(rawValue: 1 << 16)
    /// Stored week closes (1 request): only the recompute walk
    /// rewrites these, so only the recompute pass reloads them.
    public static let debtHistory = FundsRefreshScope(rawValue: 1 << 17)
    public static let debtAudit = FundsRefreshScope(rawValue: 1 << 18)
    public static let debtSnapshots = FundsRefreshScope(rawValue: 1 << 19)
    /// Merchant rules + aliases (2 requests).
    public static let merchantRules = FundsRefreshScope(rawValue: 1 << 20)
    public static let expenses = FundsRefreshScope(rawValue: 1 << 21)
    public static let eventFunds = FundsRefreshScope(rawValue: 1 << 22)
    public static let calculatorIncome = FundsRefreshScope(rawValue: 1 << 23)
    /// Decided split-refund items + refund destination
    /// decisions (2 requests): the charity summary's decided
    /// reductions/credits derive from them, and a Review-tab
    /// decision triggers the recompute pass that reloads them.
    public static let charityDecidedInputs = FundsRefreshScope(rawValue: 1 << 24)

    /// The whole allowance bundle (5 requests), as `refresh()`
    /// loads it.
    public static let allowance: FundsRefreshScope = [.allowanceBase, .allowanceSettings]
    /// The whole debt bundle (7 requests), as `refresh()`
    /// loads it.
    public static let debt: FundsRefreshScope = [
        .debtWeek, .debtRule, .debtPayments, .debtAdjustments,
        .debtHistory, .debtAudit, .debtSnapshots,
    ]
    /// Every charity part (9 requests with splits), as
    /// `refresh()` loads it.
    public static let charity: FundsRefreshScope = [
        .splits, .charityIncome, .charitySettings, .charityGiven,
        .charityCashGifts, .charitySurplusCredit, .charityDecidedInputs,
    ]

    /// After the debounced week-close walk rewrote the stored
    /// closes (owner, Dec 15, 2026): only what the walk — or
    /// the mutation that triggered it, possibly on another
    /// tab's view model — can have moved. The walk writes
    /// week_closes, surplus_releases, fund_ledger,
    /// debt_payments, held_refunds, restoration_entries and
    /// audit rows; a surplus sent to Tzedaka lands as a notice.
    /// Transactions reload because the triggering mutation may
    /// have reclassified a row on the Transactions tab (this
    /// instance's feeds/counts derive from the history), and
    /// charity reassembles from cached inputs over the fresh
    /// history. Top-ups, savings records, calculator income,
    /// event funds and the debt rule/adjustments/snapshots/
    /// rule-audit cannot move in the walk (event-fund changes
    /// reload on the Funds instance that made them), so they
    /// stay last-known.
    public static let afterWeekRecompute: FundsRefreshScope = [
        .transactions, .fund, .splits, .charityDecidedInputs,
        .charitySurplusCredit, .charityReassemble,
        .allowance, .debtWeek, .debtPayments, .debtHistory,
        .merchantRules, .expenses,
    ]

    /// Base request count of this scope (paged loads counted
    /// once — transactions/ledger/top-ups can add pages).
    /// Pinned by tests so a scope cannot silently grow back
    /// toward the full refresh.
    public var baseRequestCount: Int {
        var count = 0
        if contains(.transactions) { count += 1 }
        if contains(.fund) { count += 3 }
        if contains(.topups) { count += 1 }
        if contains(.savings) { count += 1 }
        if contains(.charityIncome) { count += 2 }
        if contains(.charitySettings) { count += 1 }
        if contains(.charityGiven) { count += 1 }
        if contains(.charityCashGifts) { count += 1 }
        if contains(.charitySurplusCredit) { count += 1 }
        if contains(.splits) { count += 1 }
        if contains(.allowanceBase) { count += 1 }
        if contains(.allowanceSettings) { count += 4 }
        if contains(.debtWeek) { count += 1 }
        if contains(.debtRule) { count += 1 }
        if contains(.debtPayments) { count += 1 }
        if contains(.debtAdjustments) { count += 1 }
        if contains(.debtHistory) { count += 1 }
        if contains(.debtAudit) { count += 1 }
        if contains(.debtSnapshots) { count += 1 }
        if contains(.merchantRules) { count += 2 }
        if contains(.expenses) { count += 1 }
        if contains(.eventFunds) { count += 1 }
        if contains(.calculatorIncome) { count += 1 }
        if contains(.charityDecidedInputs) { count += 2 }
        return count
    }
}

/// View model for the Funds tab, the Review area, and Trash
/// (live web v66, CLONE_SPEC §§9, 11).
///
/// The server is authoritative for every figure: week math comes from
/// compute-week (not used here), fund/charity figures are display
/// aggregations over rows the server computed (`FundSummary` /
/// `CharitySummary`), and every refusal is shown through
/// `OnBudgetError.displayMessage` — the specific refusals keep their
/// plain text; raw server text is mapped to a generic line, never
/// shown (owner report, Nov 11, 2026).
///
/// TWO SERVER DEFECTS that affected these screens were fixed live
/// in web PR #62 (Nov 9, 2026) and the native was built to the
/// intended behaviour from the start, so no clone change was needed:
/// 1. Merged duplicates now record `pre_exclusion_state` and can be
///    restored from Trash. 2. Held refunds are released on
///    `status='held'` (the CHECK's releasable state); this UI still
///    treats `held` AND `pending` as releasable so a legacy 'pending'
///    row, if one ever appears, is not stranded. A server refusal
///    surfaces verbatim in an alert.
@MainActor
public final class FundsViewModel: ObservableObject, ClosedWeekConfirming {
    public let context: FundsContext

    /// The shared whole-history cache (speed, Dec 15, 2026): the
    /// Funds tab, the Review page and the Transactions tab read
    /// the same history through this one copy instead of each
    /// fetching it. Injectable for tests; the app shares
    /// `TransactionHistoryCache.shared` across every instance,
    /// including throwaway sheet instances.
    public var historyCache: TransactionHistoryCache = .shared

    /// Called after a mutation that can change week math succeeds
    /// (duplicate merge, refund link/release, split-refund
    /// decision, expense tag/remove, fund delete, restore, debt
    /// payment/clear/add/set, allowance-to-fund transfer, charity
    /// income record/correct/reverse, cash gifts, debt rule, base /
    /// temporary allowance, weekly set-aside, rule merge —
    /// owner, Dec 2, 2026: "It should recompute whenever a
    /// change happens, no?"). The shell / owning view wires it to
    /// `AppViewModel.requestWeekRecompute()`; nil in previews /
    /// tests, where no recompute runs. Display-only changes
    /// (renames, icons, Keep Both, P2P answers) never call it.
    public var onWeekMathChanged: (() -> Void)?

    /// Owner, Dec 15, 2026 — fund cards visible but not tappable
    /// for seconds: the full refresh also loaded the Review
    /// queues (~13 reads + suggestion compute over the whole
    /// history) on the Funds-tab instance, whose page never shows
    /// them. Every @Published assignment re-rendered the whole
    /// Funds page on the main actor, so taps queued behind the
    /// storm. The shell's Funds instance (and Home's sheet
    /// instance) set this false; the Review instance keeps the
    /// default, so post-resolve refreshes still reload its queues.
    public var loadsReviewOnRefresh = true

    /// The household's custom fund names (build 43, owner Nov 17,
    /// 2026 — item 16, fund rename propagation): the `fund_names`
    /// map, synced from `appState.fundNames` by the owning view
    /// (FundsView; the Actions sheet's throwaway instance gets it
    /// from the sheet's `fundNames`). [:] means the defaults. Every
    /// user-facing string below reads through the helpers, never a
    /// hardcoded default name.
    public var fundNames: [String: String] = [:]

    /// The funds' CURRENT display names (build 43, item 16).
    public var fundName: String { FundSectionID.fund.displayName(customNames: fundNames) }
    public var charityName: String { FundSectionID.charity.displayName(customNames: fundNames) }
    public var debtName: String { FundSectionID.debt.displayName(customNames: fundNames) }
    public var spendingName: String { FundSectionID.spending.displayName(customNames: fundNames) }

    // MARK: - Load state

    @Published public var isLoading = false
    /// True once the four fund cards have all resolved (success or
    /// failure) in the current session — the cards reveal TOGETHER
    /// (owner, Nov 16, 2026 — build 38; hardened Nov 17, 2026 —
    /// build 42). Before that, on the very first load, all four show
    /// skeletons; after it flips, a card shows its value or its
    /// error, never a skeleton. Refreshes keep last-known values on
    /// screen (nothing is cleared at the start), so a refresh never
    /// blanks the page to skeletons. This is the ONE page-ready
    /// gate: every card's `isLoading` is just `!cardsReady` — a
    /// card never reveals on its own data alone, so a fast card
    /// cannot appear while a slow one still shows a skeleton (the
    /// build-41 fault: each card gated on its own data being nil
    /// AND !cardsReady, so the first card to load revealed
    /// immediately). The expanded detail is gated the same way.
    @Published public var cardsReady = false
    /// Readiness flags for the supporting loads (owner loading
    /// mandate, Nov 26, 2026): each flips true once its load has
    /// resolved (success or failure — a failed read is an empty
    /// list or an error, never a lingering skeleton), so the views
    /// that read that data can show skeletons until it is known
    /// instead of a false empty state that fills in after first
    /// paint. `cardsReady` does NOT cover these: the page reveals
    /// before they land, so a list opened in that window would
    /// flash "No … yet" and then grow rows.
    /// - expensesReady: the tagged recurring expenses.
    /// - savingsReady: the past savings records.
    /// - calculatorDataReady: transactions + expenses + shared
    ///   Calculator income together — everything the Weekly
    ///   Budget Calculator and the tag-a-charge picker read.
    @Published public var expensesReady = false
    @Published public var savingsReady = false
    @Published public var calculatorDataReady = false
    /// Which action is in flight (per-row busy state + double-tap guard).
    @Published public var busyAction: String?

    /// In-flight guarded actions, by key (build 140): the old
    /// single `busyAction` string dropped ANY second action
    /// outright — the owner's Dec 2 Xfinity expense create
    /// vanished while another guarded action was in flight, with
    /// no toast and no alert, and no row ever reached the DB.
    /// Only the SAME key blocks (a double-tap of one button);
    /// different actions run together. `busyAction` above stays
    /// the (single) UI busy display, last writer wins.
    private var busyGuardedKeys: Set<String> = []

    /// Claim a busy key (same rule as `guarded`): false when this
    /// key is already in flight. Pairs with `releaseBusyKey`.
    private func claimBusyKey(_ key: String) -> Bool {
        guard !busyGuardedKeys.contains(key) else { return false }
        busyGuardedKeys.insert(key)
        busyAction = key
        return true
    }

    private func releaseBusyKey(_ key: String) {
        busyGuardedKeys.remove(key)
        if busyAction == key { busyAction = nil }
    }
    @Published public var toast: Toast?
    @Published public var alertTitle: String?
    @Published public var alertMessage: String?

    /// Closed-week confirm awaiting the admin's answer (owner,
    /// Dec 3, 2026 — closed-week guard, v1): set by a guarded
    /// mutation's pre-check (or the `closed_week` backstop) when
    /// the row's week is closed. FundsView and ReviewPageView each
    /// render the native alert from this (T-P2-1: the alert must
    /// live on the presenting surface); Continue calls
    /// `confirmClosedWeek(_:)` with the presented pending, Cancel
    /// nils this.
    @Published public var pendingClosedWeek: ClosedWeekConfirm?

    // MARK: - Closed-week guard (owner, Dec 3, 2026 — v1)

    /// The pre-check for one row: its closed week, if any. Nil
    /// when the week is open, unclosed, or locked.
    private func closedWeekFor(_ transaction: Transaction) async -> ClosedWeek? {
        await closedWeek(for: transaction.date, householdId: context.householdId, postgrest: context.client.postgrest)
    }

    /// Run an RPC with the `closed_week` backstop: on a
    /// `closed_week` refusal, store the pending confirm (from the
    /// week the server named in its own message — Dec 3, 2026,
    /// N-F2 — falling back to the row's own week when the message
    /// carries no parseable week) and return false instead of
    /// throwing, so the caller skips its success steps and
    /// `guarded` sees a clean return. True when the RPC applied.
    /// Other errors rethrow. A row whose date does not parse has
    /// no week to name — the RPC runs bare and a refusal
    /// propagates (unreachable in practice: dates arrive as
    /// yyyy-MM-dd from the server).
    private func runGuardedRPC(_ transaction: Transaction, mutation: ClosedWeekMutation, work: () async throws -> Void) async throws -> Bool {
        guard let weekStart = MoneyFormat.sunday(for: transaction.date) else {
            try await work()
            return true
        }
        do {
            try await work()
            return true
        } catch let error as OnBudgetError {
            if let message = closedWeekRefusalMessage(error) {
                let week = ClosedWeek.fromServerMessage(message) ?? ClosedWeek(weekStart: weekStart)
                pendingClosedWeek = ClosedWeekConfirm(week: week, mutation: mutation)
                return false
            }
            throw error
        }
    }

    public func confirmClosedWeek(_ pending: ClosedWeekConfirm) async -> Bool {
        // Dec 4, 2026 (owner — vacation fix): the pending comes in
        // as the argument (the value the alert presented) — the
        // published state may already be nil, because the alert's
        // dismissal clears it before the Continue Task runs. Clear
        // the state only if it still holds this same pending (a
        // newer guard may have replaced it while the alert was up).
        if pendingClosedWeek?.id == pending.id { pendingClosedWeek = nil }
        switch pending.mutation {
        case .delete(let transaction, let reason):
            return await deleteFundTransaction(transaction, reason: reason, confirmClosedWeek: true)
        case .restore(let transaction):
            await restoreTransaction(transaction, confirmClosedWeek: true)
            return true
        case .restoreResolvedDuplicate(let candidate):
            await restoreResolvedDuplicate(candidate, confirmClosedWeek: true)
            return true
        case .linkRefund(let refund, let purchase):
            await linkRefundToPurchase(refund: refund, purchase: purchase, confirmClosedWeek: true)
            return true
        case .unlinkRefund(let refund):
            guard let linked = linkedRefunds.first(where: { $0.refund.id == refund.id }) else { return false }
            await unlinkLinkedRefund(linked, confirmClosedWeek: true)
            return true
        case .decideRefundDestination(let refund, let destination, let fundId):
            await decideRefundDestination(refund: refund, destination: destination, fundId: fundId, confirmClosedWeek: true)
            return true
        case .changeRefundDestination:
            // Produced only by the Transactions view model.
            return false
        case .resolveDuplicate(let candidate, let action):
            await resolveDuplicate(candidate, action: action, confirmClosedWeek: true)
            return true
        case .reclassify, .exclude:
            // Produced only by the Transactions view model, never here.
            return false
        }
    }

    // MARK: - Fund balances

    @Published public var fundSummary: FundSummary?
    /// The fund ledger rows (build 40, Nov 16, 2026): the fund's
    /// signed ledger. Stored (not just used for the summary) so the
    /// Activity & Transactions feed can show 'allocation' entries
    /// — cash spent / fund spending — which are NOT transaction rows
    /// and otherwise appear nowhere.
    @Published public var fundLedger: [FundLedgerEntry] = []
    @Published public var fundError: String?

    // MARK: - Top-ups (admin, read-only history)

    @Published public var topups: [FundTopup] = []
    @Published public var topupsError: String?

    // MARK: - Charity

    @Published public var charitySummary: CharitySummary?
    @Published public var charitySettings: CharitySettings?
    @Published public var charityError: String?
    @Published public var charityIncome: [CharityIncome] = []
    @Published public var charityIncomeError: String?
    /// Cash gifts given off-card (build 40, Nov 16, 2026): recorded
    /// on the charity fund, NOT transaction rows. Their sum is added
    /// to Given in loadCharity(); they also appear in the Charity
    /// Activity & Transactions feed.
    @Published public var charityCashGifts: [CharityCashGift] = []

    // MARK: - Carried Debt fund (build 29)

    /// The repayment rule in effect. Nil until loaded; a missing row
    /// means the default 25% rule. Nil after a failed read (the
    /// tables not applied yet) — the rule editor and the debt
    /// actions hide then, while the balance still shows.
    @Published public var debtRule: DebtRule?
    /// Every debt payment, newest first (all sources).
    @Published public var debtPayments: [DebtPayment] = []
    /// Manual debt changes, newest first (build 41 — Add/Set debt).
    /// Fault-tolerant: the table does not exist until
    /// add-set-debt.sql is applied, so a failed read is an empty
    /// list, never a failed card (same pattern as the cash gifts).
    @Published public var debtAdjustments: [DebtAdjustment] = []
    /// The current week's figures from compute-week: D is
    /// `carriedDebtCents`, P is `debtPaymentCents` (nil on the old
    /// server — then the old display).
    @Published public var debtWeek: WeekResult? {
        didSet { recomputePurchasesThisWeek() }
    }
    /// Closed weeks, newest first — "Where it came from".
    @Published public var debtHistory: [WeekClose] = []
    /// The set-aside target + mode in effect when each week opened
    /// (Dec 3, 2026 — FD-A8): the Week Breakdown recovers a closed
    /// week's spending from its snapshot target. Fault-tolerant —
    /// a failed read (old server, no table) is an empty list and
    /// the breakdown falls back to the pre-FD-A8 recovery.
    @Published public var setAsideSnapshots: [SetAsideWeekSnapshot] = []

    /// Effective set-aside target per week start (Dec 3, 2026 —
    /// FD-A8): the snapshot's amount when the mode was on, 0 when
    /// it was off or no snapshot exists (weeks that closed before
    /// the feature had no set-aside deduction).
    public var setAsideTargetByWeek: [String: Int] {
        Dictionary(
            setAsideSnapshots.map { ($0.weekStart, $0.effectiveTargetCents) },
            uniquingKeysWith: { first, _ in first }
        )
    }
    /// Rule rows the audit log recorded ("Debt repayment rule changed").
    @Published public var debtRuleAudit: [AuditLogEntry] = []
    @Published public var debtError: String?

    // MARK: - Savings (read-only)

    @Published public var savings: [SavingsLedgerEntry] = []
    @Published public var savingsError: String?

    // MARK: - Review (admin)

    @Published public var restorations: [RestorationEntry] = []
    /// Restorations worth showing (owner, Dec 16, 2026): $0 rows
    /// hidden, exact repeats deduped — five identical
    /// "Restored $0 · Debt cut $0" rows said nothing.
    public var visibleRestorations: [RestorationEntry] {
        var seen = Set<String>()
        return restorations.filter { e in
            guard e.restoredSurplusCents != 0 || e.debtReductionCents != 0 || e.fundCreditCents != 0 else { return false }
            let key = "\(e.weekStart)|\(e.restoredSurplusCents)|\(e.debtReductionCents)|\(e.fundCreditCents)"
            return seen.insert(key).inserted
        }
    }
    @Published public var restorationsError: String?
    @Published public var heldRefunds: [HeldRefund] = []
    @Published public var heldError: String?
    @Published public var pendingDuplicates: [DuplicateCandidate] = []
    @Published public var duplicateTransactions: [UUID: Transaction] = [:]
    @Published public var duplicatesError: String?
    @Published public var pendingP2PReview: [P2PReviewItem] = []
    @Published public var p2pReviewTransactions: [UUID: Transaction] = [:]
    @Published public var p2pReviewError: String?
    /// Split parts by transaction id (owner, Dec 1, 2026 —
    /// Purchases & Tzedaka only): the household's whole split
    /// list, loaded best-effort before the charity summary is
    /// computed (a failed read leaves the map empty — the Tzedaka
    /// parts then read as $0 until the server half lands, never
    /// a failed card).
    @Published public var splitParts: [UUID: [SplitAllocation]] = [:]
    /// Split refunds awaiting a decision (owner, Dec 1, 2026):
    /// a refund on a split charge — the user decides which part
    /// it comes off. Pending items affect NO totals yet.
    @Published public var pendingSplitRefundReview: [SplitRefundReviewItem] = []
    /// Both sides of each split-refund item, by transaction id:
    /// the refund row and the split purchase it came from.
    @Published public var splitRefundReviewTransactions: [UUID: Transaction] = [:]
    @Published public var splitRefundReviewError: String?
    /// Decided split refunds (owner, Dec 1, 2026): the answers
    /// already given, newest first, listed read-only — they do
    /// NOT count toward the Review badge or the all-clear (they
    /// are already dealt with, like Resolved Duplicates).
    @Published public var decidedSplitRefundReview: [SplitRefundReviewItem] = []
    @Published public var decidedSplitRefundReviewTransactions: [UUID: Transaction] = [:]
    @Published public var decidedSplitRefundReviewError: String?
    /// Decided refund destinations (owner, Dec 9, 2026 — refund
    /// choose-category): where each dismissed refund's money went,
    /// newest first, listed read-only in the Decided tab. They do
    /// NOT count toward the Review badge or the all-clear — they
    /// are already dealt with, like Decided Split Refunds.
    @Published public var decidedRefundDestinations: [RefundDestinationDecision] = []
    @Published public var decidedRefundDestinationTransactions: [UUID: Transaction] = [:]
    @Published public var decidedRefundDestinationError: String?
    /// Refund ids decided to a fund other than Spending — the money
    /// left Spending and must not net against week charges (the
    /// server excludes them from the unlinked walk; the app
    /// excludes them from spending netting via
    /// `nonSpendingRefundIds`).
    public var nonSpendingDecidedRefundIds: Set<UUID> {
        Set(decidedRefundDestinations.filter { $0.isNonSpending }.map { $0.refundId })
    }
    /// Tzedaka Available credit from refunds decided to Tzedaka
    /// (owner, Dec 9, 2026): the money went back to Tzedaka, so it
    /// increases what is left to give. Read from the decided rows
    /// and their refund amounts.
    public var refundTzedakaCreditCents: Int {
        decidedRefundDestinations.filter { $0.destination == .tzedaka }.reduce(0) {
            $0 + abs(decidedRefundDestinationTransactions[$1.refundId]?.amountCents ?? 0)
        }
    }
    /// Decided P2P payments (owner, Nov 30, 2026 — Decided
    /// Payments): the answers already given, newest first, each
    /// changeable from the Review page. These do NOT count toward
    /// the Review badge or the all-clear — they are already dealt
    /// with, like Resolved Duplicates.
    @Published public var resolvedP2PReview: [P2PReviewItem] = []
    @Published public var resolvedP2PReviewTransactions: [UUID: Transaction] = [:]
    @Published public var resolvedP2PReviewError: String?
    @Published public var resolvedDuplicates: [DuplicateCandidate] = []
    @Published public var resolvedError: String?
    /// Possibly Same Merchant (owner, Nov 30, 2026): merchants
    /// that look like the same merchant under two spellings (one
    /// name contained in the other, same words with a different
    /// ending). The app only ever suggests — never auto-merges.
    /// `merchantPairEntries` is the entry list the candidates were
    /// built from, so a merge can find the merged spelling's rule.
    @Published public var merchantPairCandidates: [MerchantPairCandidate] = []
    @Published public var merchantPairsError: String?
    private var merchantPairEntries: [MerchantEntry] = []
    /// Conflicting merchant rules (build 140, owner Dec 2, 2026 —
    /// TOIREM / TOIREMORG): two rules that can match the same
    /// merchant but disagree. Detection runs server-side on every
    /// Review load; the section offers Keep Both or opening one
    /// rule in the editor. Never auto-merges, never auto-deletes.
    @Published public var ruleConflicts: [MerchantRuleConflict] = []
    @Published public var ruleConflictsError: String?
    /// Decided merchant-rule conflicts (owner, Dec 2, 2026 —
    /// Review tabs): Keep Both and Merged pairs, newest decided
    /// first, for the Decided tab. These do NOT count toward the
    /// Review badge or the all-clear — they are already dealt
    /// with, like Resolved Duplicates.
    @Published public var resolvedRuleConflicts: [MerchantRuleConflict] = []
    @Published public var resolvedRuleConflictsError: String?
    /// Refunds already linked to a purchase (owner, Dec 2, 2026 —
    /// Review tabs): read-only history for the Decided tab, newest
    /// refund first. Built in `loadRefundSuggestions` from the same
    /// whole-history load as the suggestions — no extra fetch.
    @Published public var linkedRefunds: [LinkedRefund] = []
    /// Grouped by refund (RefundSuggestions.compute) — one entry per
    /// unlinked refund with suggestions, so the section count and
    /// `reviewCount` count refunds, not (refund, purchase) pairs.
    @Published public var refundSuggestions: [RefundSuggestionGroup] = []
    @Published public var hasUnlinkedRefunds = false
    @Published public var refundLinksError: String?

    // MARK: - Transactions (whole history, for Trash / charity / suggestions)

    @Published public var allTransactions: [Transaction] = [] {
        didSet { recomputePurchasesThisWeek() }
    }
    @Published public var transactionsError: String?

    /// Merchant rename rules for this household (build 41 — owner,
    /// Nov 16, 2026: the Activity feeds resolve merchant names at
    /// render time through the same rules the Transactions list gets
    /// from the server rewrite). Loaded best-effort: a failed read
    /// leaves the list empty and the feeds show raw names as they
    /// do today — never an error state, never a blank feed.
    @Published public var merchantRules: [MerchantRule] = []

    /// Confirmed merchant aliases for this household (owner,
    /// Dec 2, 2026 — display follows aliases): the other half of
    /// the feeds' name resolution — a merged bank row reads under
    /// its rule's display name through the alias. Loaded
    /// alongside the rules in `loadMerchantRules`, best-effort
    /// the same way: a failed read leaves the list empty and the
    /// feeds show their direct-rule names, as before.
    @Published public var merchantAliases: [MerchantAlias] = []

    /// Recurring expenses for this household (build 67, owner Nov
    /// 23, 2026): the tagged expenses — one row per transaction
    /// tagged as an Expense. Loaded best-effort, like the merchant
    /// rules: a failed read leaves the list empty (the Weekly
    /// sheet's Recurring Expenses row reads "No expenses yet"
    /// and the Calculator's expenses section reads empty) rather
    /// than failing the page. Live (not trashed) expenses only:
    /// an excluded expense keeps its row, and restoring the
    /// transaction brings it back — the filter below drops rows
    /// whose linked transaction is in the Trash.
    @Published public var expenses: [RecurringExpense] = []

    // MARK: - Event spending funds (owner, Nov 28, 2026 — core)

    /// The household's event funds, newest first (supabase/event-funds.sql).
    /// Loaded best-effort, like `expenses`: a failed read leaves the
    /// list empty (the table does not exist until the SQL lands) —
    /// never a failed page.
    @Published public var eventFunds: [EventFund] = []
    /// True once the event-funds load has resolved (success or
    /// failure), so the Funds section can show its skeletons until
    /// it is known instead of a false empty state.
    @Published public var eventFundsReady = false
    /// Owner, Nov 29, 2026 — a failed funds load must never read
    /// as "no funds": the section shows this error + a retry
    /// instead of the empty state (see eventFundsSection).
    @Published public var eventFundsError: String?

    /// The funds that are live right now (active + not past their
    /// end date). Ended funds and date-expired funds leave this list for
    /// `previousEventFunds` (owner, Dec 14, 2026) — their tagged
    /// purchases stay as they were, out of weekly spending. The Savings
    /// fund is NOT here: it is not an event fund and never renders
    /// in the event-fund lists — it has its own card, and the
    /// picker offers it first.
    public var activeEventFunds: [EventFund] {
        EventFund.partition(eventFunds, asOf: TransactionFormatting.nyTodayString()).current
    }

    /// Funds whose time slot is over (owner, Dec 14, 2026):
    /// status 'ended' or end date passed. They leave the
    /// automatic list and sit behind the collapsed "Previous
    /// Funds" button at the bottom of Funds, most recently
    /// ended first (a fund ended by status with no end date
    /// sorts last). Final figures and actions stay available
    /// there; Home never shows them.
    public var previousEventFunds: [EventFund] {
        EventFund.partition(eventFunds, asOf: TransactionFormatting.nyTodayString()).previous
            .sorted { ($0.endsOn ?? "") > ($1.endsOn ?? "") }
    }

    /// The permanent ledger-backed Savings fund (owner, Dec 1,
    /// 2026 — Savings is a spending fund): the one `kind ==
    /// "savings"` row, when the migration has created it.
    public var savingsFund: EventFund? {
        eventFunds.first(where: \.isSavings)
    }

    /// The Savings card's Cap: the fund ledger sum (Available).
    /// The event_funds row's amount_cents is informational only —
    /// the ledger is the book.
    public var savingsCapCents: Int {
        fundSummary?.availableCents ?? 0
    }

    /// What Savings has spent: its tagged charges, minus refunds
    /// linked to those charges (refunds restore the cap).
    public var savingsSpentCents: Int {
        guard let fund = savingsFund else { return 0 }
        return eventFundSpentCents(fund)
    }

    /// The Savings card's Remaining: Cap minus Spent. It CAN go
    /// negative — tagging beyond the cap is allowed (owner, Dec 1,
    /// 2026) — so this deliberately does NOT floor at zero the
    /// way `EventFund.leftCents` does.
    public var savingsRemainingCents: Int {
        savingsCapCents - savingsSpentCents
    }

    /// What one fund has spent, from the loaded whole-history
    /// transactions (tagged charges minus their linked refunds).
    public func eventFundSpentCents(_ fund: EventFund) -> Int {
        EventFund.spentCents(transactions: allTransactions, fundId: fund.id)
    }

    // MARK: - Calculator income (shared household store)

    /// The household's Calculator income sources (build 69,
    /// owner Nov 24, 2026 — "Calculator should be per
    /// household"): the Expected Income rows from the shared
    /// `calculator_income` table, so every member sees the same
    /// income and the same suggested budget on every device.
    /// Loaded by `refresh()` and by `ensureCalculatorIncomeLoaded()`
    /// when the Calculator opens. Fault-tolerant like `expenses`:
    /// a failed read is an empty list, never a failed page.
    @Published public var calculatorIncome: [CalculatorItem] = []
    /// When the shared income was last loaded — the Calculator
    /// refetches on open only when stale (older than 60s), so a
    /// member always sees another member's latest entries without
    /// a fetch on every sheet open.
    public private(set) var calculatorIncomeLoadedAt: Date?

    /// The live expenses: `expenses` minus rows whose linked
    /// transaction is excluded (in the Trash). The list, the
    /// Weekly sheet row and the Calculator all read this, never
    /// the raw array. Build 78: a from-scratch expense has no
    /// linked transaction (transactionId nil) — it has nothing
    /// to trash, so it is always kept.
    public var liveExpenses: [RecurringExpense] {
        let trashedIds = Set(allTransactions.filter { $0.isInTrash }.map(\.id))
        return expenses.filter { expense in
            guard let transactionId = expense.transactionId else { return true }
            return !trashedIds.contains(transactionId)
        }
    }

    // MARK: - Allowance (Temporary Allowance preview)

    @Published public var baseAllowanceCents: Int?
    /// The Purchases count for the Spending breakdown's last row
    /// (owner, Dec 9, 2026 — Funds six-row alignment): the same
    /// count the Weekly Allowance sheet shows — charges that are
    /// not reversed, not tagged to an event fund, in the current
    /// week, Trash filtered out first (the same rule Home uses:
    /// `Transaction.countsAsPurchase`, the same as compute-week).
    /// Nil while the week's figures are unknown, so the row is
    /// absent until the count is known — the breakdown never
    /// shows a stale count. The whole-history transactions are
    /// already loaded before `cardsReady`, so the count is ready
    /// when the breakdown renders.
    ///
    /// Precomputed (owner, Dec 16, 2026 — the Spending card did
    /// not dropdown instantly while the other fund cards did):
    /// this used to be a computed property scanning the WHOLE
    /// history on every read, and the breakdown read it once
    /// per row (the ForEach re-evaluated `spendingBreakdownRows`
    /// for every index) — each scan date-parsing every
    /// transaction — all on the main thread inside the tap's
    /// render, before the card could open. The other cards'
    /// breakdowns are plain literals off published figures, so
    /// they opened at once. Like Home's `purchasesThisWeek`,
    /// the count is now computed when its inputs land
    /// (`allTransactions` / `debtWeek` didSet) and read as a
    /// stored value at render — expanding the card does no
    /// history scan and no fetch.
    @Published public private(set) var purchasesThisWeek: Int?

    private func recomputePurchasesThisWeek() {
        let next = debtWeek.map {
            FundsPurchasesCount.count(transactions: allTransactions, weekStart: $0.weekStart)
        }
        if purchasesThisWeek != next { purchasesThisWeek = next }
    }
    @Published public var allowanceExplicitlySet = false
    /// Non-nil when the base allowance failed to load, so the
    /// Temporary Allowance form can say so with a retry instead of
    /// showing a bare amount field with no preview (F-P2-14).
    @Published public var allowanceError: String?

    /// The household's large-purchase threshold, in cents (Nov 16,
    /// 2026 — the Spending fund setting). Nil until loaded, and nil
    /// when the column is not yet migrated; the server defaults it
    /// to $100. The Funds page shows $100.00 when this is nil.
    @Published public var largePurchaseThresholdCents: Int?

    /// The weekly set-aside for Extra Spending, in cents (owner,
    /// Dec 2, 2026 — spec §3.9): the one stored value behind both
    /// editors (the allowance-settings field and the Calculator
    /// line). Nil until loaded; the settings editor shows its
    /// skeleton until then rather than a $0 that might overwrite a
    /// real value. The server defaults it to $0.
    @Published public var weeklySetAsideCents: Int?
    /// Whether the weekly set-aside is ON (owner, Dec 3, 2026 —
    /// set-aside redesign, Model B): the on/off switch next to the
    /// amount, same pattern as the debt rule's off mode. OFF = no
    /// automatic weekly amount; the amount stays SAVED (paused, not
    /// erased), so turning it back on needs no re-typing. Manual
    /// "Add from Allowance" still works when off. True until loaded
    /// (the server DEFAULTs the mode to 'on', so the live $75 stays
    /// active); a missing column (migration not yet applied) reads
    /// as on, never a failed allowance card.
    @Published public var weeklySetAsideOn: Bool = true

    /// Where the remainder of a week-close surplus goes when it
    /// releases (owner, Dec 9, 2026 — surplus destination): the
    /// household's choice, shown on the Debt card. Server DEFAULT
    /// 'debt'; nil/unset reads as debt, so the row never shows a
    /// blank choice while the migration is still landing. The
    /// close-time surplus-to-debt step is unchanged — leftover
    /// first pays carried debt; this governs only where the
    /// REMAINDER goes. The setting is snapshotted when a week
    /// closes, so a change applies from the next week that closes,
    /// not to an already-pending surplus.
    @Published public var surplusDestination: SurplusDestination = .debt
    /// The event fund the surplus goes to, when the choice is an
    /// event fund — nil for every other destination.
    @Published public var surplusDestinationFundId: UUID?

    /// The current surplus choice as the Debt card shows it: the
    /// event fund's name when the choice is an event fund, else
    /// the plain label.
    public var surplusDestinationDisplayName: String {
        surplusDestination.displayName(fundId: surplusDestinationFundId, eventFunds: activeEventFunds, fundNames: fundNames)
    }

    /// This week's effective total allowance (base less this week's
    /// debt payment, plus any temporary amount) — the figure the
    /// Spending face shows. Falls back to the stored base while the
    /// week's figures are still loading.
    public var currentWeekTotalCents: Int? {
        if let week = debtWeek {
            return week.baseAvailableCents + week.tempCents
        }
        return baseAllowanceCents
    }

    /// Best-effort push-notify call (Nov 16, 2026). A notification
    /// must never fail the action that triggered it — failures are
    /// silent. The server re-reads the data and derives copy +
    /// recipients itself; the caller only names the type and event.
    private func notifyPush(_ payload: [String: Any]) async {
        do {
            _ = try await context.client.functions.pushNotify(payload: payload)
        } catch {
            // Silent: the action already succeeded; the push is extra.
        }
    }

    /// Client key for the in-flight top-up, reused across retries of
    /// the same attempt (idempotency — live.js:4638-4640).
    private var topupClientKey: String?

    public init(context: FundsContext) {
        self.context = context
    }

    // MARK: - Derived

    /// Review badge count: pending held refunds + pending duplicate
    /// pairs + pending P2P review items + possible-same-merchant
    /// pairs + refunds with link suggestions (one per refund, not
    /// one per candidate pair) + pending split-refund reviews +
    /// conflicting merchant rules (Dec 3, 2026 — R-N1: the badge
    /// undercounted when only rule conflicts were pending, so the
    /// Transactions banner never showed while the Pending tab
    /// listed them). Spec §9.2.
    public var reviewCount: Int {
        pendingHeldRefunds.count + pendingDuplicates.count + pendingP2PReview.count + merchantPairCandidates.count + refundSuggestions.count + pendingSplitRefundReview.count + ruleConflicts.count
    }

    /// Held rows still awaiting a decision. The live CHECK stores
    /// `held`; the pre-fix web code stored `pending` — both mean
    /// "awaiting decision" and both get a Release button.
    public var pendingHeldRefunds: [HeldRefund] {
        heldRefunds.filter { $0.status == "held" || $0.status == "pending" }
    }

    /// Held rows already decided (written off or resolved) — the
    /// Decided tab's history. Owner, Dec 2, 2026 — pending held
    /// refunds live on Pending now, so the Decided restorations
    /// section reads this, not `heldRefunds`.
    public var decidedHeldRefunds: [HeldRefund] {
        heldRefunds.filter { $0.status != "held" && $0.status != "pending" }
    }

    /// Trash rows: excluded rows only, from the same load as
    /// Transactions (spec §11).
    public var trashRows: [Transaction] {
        allTransactions.filter { $0.isInTrash }
    }

    // MARK: - Carried Debt fund (build 29)

    /// The current carried-debt balance D, from this week's compute-week.
    public var debtBalanceCents: Int? { debtWeek?.carriedDebtCents }
    /// This week's payment P, from compute-week (nil on the old server).
    public var debtPaymentCents: Int? { debtWeek?.debtPaymentCents }

    /// The debt at the start of the current week (owner, Dec 2,
    /// 2026): the last closed week's outgoing debt — the balance
    /// the week opened with, before this week's payments. Nil
    /// until a week has closed; the card hides the row then,
    /// never a $0 that would be wrong. The current balance can
    /// sit below it (a Pay from Extra Fund / Clear this week) —
    /// that drop is the point of showing both.
    public var debtWeekStartCents: Int? { debtHistory.first?.outgoingDebtCents }

    /// The rule's preview: the weekly payment and the week-starts-at
    /// figure, from the base only ("Each week $X goes to debt — the
    /// week starts at $Y"). Nil when the base, the balance, or the
    /// rule is unknown. The server's payment is authoritative; this
    /// shares the engine's rule exactly (DebtRule.paymentCents).
    public func debtPaymentPreview() -> (payment: Int, weekStartsAt: Int)? {
        guard let base = baseAllowanceCents, let debt = debtBalanceCents, let rule = debtRule else { return nil }
        let payment = DebtRule.paymentCents(baseCents: base, debtCents: debt, rule: rule)
        return (payment: payment, weekStartsAt: base - payment)
    }

    // MARK: - Refresh

    /// Loads every section. The four fund cards load IN PARALLEL
    /// and reveal TOGETHER (owner, Nov 16, 2026 — build 38): the
    /// old refresh awaited nine loads one after another, so the
    /// cards flipped from skeleton to loaded one by one — and
    /// Spending (#8) and Debt (#9) always came last. Now the card
    /// loads run concurrently, `cardsReady` flips once all four
    /// have resolved, and the cards flip together. Last-known values
    /// stay on screen during a refresh (nothing is cleared at the
    /// start — each load only replaces its summary on success, or
    /// sets its error on failure), so a refresh never blanks the
    /// page to skeletons. The supporting loads ride along
    /// concurrently. A failed read is an error state, never a silent
    /// empty list or stale numbers — spec §0.3.
    ///
    /// Build 42 (owner, Nov 17, 2026): the top-ups load is part of
    /// the gate too, not a supporting load — the Savings card's
    /// Pending figure folds pending top-ups in (see
    /// `savingsPendingCents`), so the card cannot reveal before
    /// they are known. Every load in the gate catches its own
    /// failure (each sets its summary or its error, never throws),
    /// so `cardsReady` still flips when a card errors — a failed
    /// card shows its error box, never a skeleton forever.
    /// The in-flight full refresh, if any (perf, Dec 14, 2026
    /// — tab-switch freeze): `refresh()` had NO coalescing, so
    /// a tab switch back during a load, a pull-to-refresh, a
    /// week-recompute refresh and a post-action refresh could
    /// stack several ~40-request loads at once, each assignment
    /// re-rendering the page. Callers now share one load; a
    /// caller that arrives mid-load asks for ONE rerun after it
    /// (never just joins it — a post-mutation refresh joining a
    /// pre-mutation load would show stale figures, the
    /// Transactions Xfinity lesson), so a burst costs at most
    /// two loads and every caller still sees its own change.
    private var refreshTask: Task<Void, Never>?
    /// True while a stale re-entry has skeletoned the page
    /// (`refreshIfNeeded`): a coalesced rerun must re-arm the
    /// skeleton instead of storming over revealed cards
    /// (build 166 first-tap fix — the first pass flipped
    /// `cardsReady` and the rerun then reloaded behind real,
    /// dead-feeling cards).
    private var skeletonUntilReveal = false
    private var refreshRerunRequested = false
    private var refreshRerunAfterMutation = false
    private var refreshRerunForceHistory = false

    /// Full refresh. `afterMutation` (speed, Dec 15, 2026): the
    /// caller just changed transactions, so the shared history
    /// cache is invalidated before reloading — no screen may
    /// read pre-mutation rows as fresh, and this refresh's
    /// history fetch starts a new flight other screens join
    /// instead of joining a pre-mutation one. A plain refresh
    /// (pull-to-refresh, re-entry, week recompute) forces a
    /// fresh history fetch too, but joins one already in flight.
    /// Passive entries (tab re-entry past the 60s guard, a sheet
    /// opening for its figures) pass `forceHistory: false`: a
    /// shared copy younger than the TTL — fetched by Review or
    /// Transactions moments ago — is as fresh as this screen's
    /// own re-entry guard already allows, so re-fetching it
    /// would be the duplicate this cache exists to remove.
    public func refresh(afterMutation: Bool = false, forceHistory: Bool = true) async {
        if let task = refreshTask {
            refreshRerunRequested = true
            refreshRerunAfterMutation = refreshRerunAfterMutation || afterMutation
            refreshRerunForceHistory = refreshRerunForceHistory || forceHistory || afterMutation
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            var nextAfterMutation = afterMutation
            var nextForceHistory = forceHistory || afterMutation
            repeat {
                self.refreshRerunRequested = false
                self.refreshRerunAfterMutation = false
                self.refreshRerunForceHistory = false
                await self.performRefresh(afterMutation: nextAfterMutation, forceHistory: nextForceHistory)
                nextAfterMutation = self.refreshRerunAfterMutation
                nextForceHistory = self.refreshRerunForceHistory
                if self.refreshRerunRequested, self.skeletonUntilReveal {
                    // Same tick as the reveal above, before any
                    // frame renders: back to skeletons for the
                    // rerun, never visible-but-dead cards.
                    self.cardsReady = false
                    self.eventFundsReady = false
                }
            } while self.refreshRerunRequested
            self.skeletonUntilReveal = false
            // Cleared inside the task, with no await between
            // the loop check and here (MainActor), so a caller
            // arriving after the loop starts a fresh load
            // instead of asking a finished task for a rerun.
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh(afterMutation: Bool, forceHistory: Bool) async {
        isLoading = true
        // No defer: `isLoading = false` is assigned explicitly
        // BEFORE the reveal below. A defer ran after
        // `cardsReady = true`, publishing one more whole-page
        // re-render over the just-revealed cards (owner,
        // Dec 15, 2026 — build 166: cards visible, first tap
        // dead). The reveal must be the load's last publish.
        // Speed (Nov 30, 2026): the whole-history transactions
        // load used to go first and everything else waited for it —
        // but only the charity summary and the refund suggestions
        // derive from the transactions. Those two start once the
        // history lands; every other load starts alongside it, so
        // the history fetch no longer sits on the critical path
        // before the cards can even start.
        if afterMutation { historyCache.invalidate() }
        // A Task (not async let) so the charity load below can
        // await it at assembly time while its own fetches run
        // alongside the history (Dec 31, 2026).
        let transactionsTask = Task { await loadTransactions(forceRefresh: forceHistory) }
        async let transactionsLoad: Void = transactionsTask.value
        // The four card loads + the supporting loads, all at once.
        async let fundLoad: Void = loadFund()
        async let topupsLoad: Void = loadTopups()
        async let savingsLoad: Void = loadSavings()
        async let allowanceLoad: Void = loadAllowance()
        async let debtLoad: Void = loadDebt()
        // One rules/aliases fetch, shared with the review load
        // below (Dec 15, 2026) — pairs/suggestions compute
        // from this same read instead of refetching it.
        let merchantRulesTask = Task { await loadMerchantRules() }
        async let expensesLoad: Void = loadExpenses()
        async let eventFundsLoad: Void = loadEventFunds()
        // Build 69 (owner, Nov 24, 2026 — "Calculator should be
        // per household"): the shared Calculator income loads here
        // too, so it is ready before the Calculator opens (no flash
        // of "Nothing added yet" while it fetches).
        async let calculatorIncomeLoad: Void = loadCalculatorIncome()
        // The charity summary ASSEMBLES from the transactions,
        // but its nine fetches are independent of the history
        // (Dec 31, 2026 — Funds skeletons): they used to start
        // only after the whole-history load landed, adding a
        // full second wave of latency behind it while the page
        // skeletoned. They now run alongside the history;
        // loadCharity awaits the history task before assembling,
        // so the figures are identical. The refund suggestions
        // inside the review load still start once it lands.
        async let charityLoad: Void = loadCharity(historyTask: transactionsTask)
        await transactionsLoad
        // Review queues only on the instance that shows them
        // (see loadsReviewOnRefresh) — never on the Funds page.
        async let reviewLoad: Void = loadReviewIfNeeded(rulesTask: merchantRulesTask)
        // The four cards reveal together once their four loads have
        // resolved (success or failure — a failed card shows its
        // error state, never a lingering skeleton). The top-ups
        // load resolves here too: the Savings Pending figure needs
        // it (build 42).
        await fundLoad
        await topupsLoad
        await charityLoad
        await allowanceLoad
        await debtLoad
        await calculatorIncomeLoad
        // Owner, Dec 15, 2026: cards must not appear before they
        // are tappable. The supporting loads used to finish AFTER
        // cardsReady flipped, and each assignment re-rendered the
        // page — real cards on screen, taps dead for seconds.
        // They are part of the reveal gate now: skeletons until
        // every page-affecting load has resolved, then the cards
        // swap in ready to tap. (Review is excluded above on the
        // Funds instance; on the Review instance it still rides
        // along after reveal, where its own page gates on it.)
        await savingsLoad
        _ = await merchantRulesTask.value
        await expensesLoad
        await eventFundsLoad
        // Review too, before the reveal (build 166 first-tap
        // fix): this used to await AFTER `cardsReady = true`,
        // with `calculatorDataReady` and the deferred
        // `isLoading = false` publishing behind it — three
        // whole-page re-renders over cards the owner was
        // already tapping. On the Funds instance the review
        // load is skipped outright; on the Review instance
        // its page gates on its own flag, so waiting here
        // delays nothing the user sees.
        await reviewLoad
        // The Calculator's three inputs (transactions first,
        // income in the gate above, expenses just now) are all
        // known — the Calculator and the tag picker can reveal
        // at once instead of filling in row by row.
        calculatorDataReady = true
        isLoading = false
        // The reveal is the LAST publish of the load: after
        // this line nothing in the refresh re-renders the
        // page, so the first tap on a revealed card expands
        // it instead of queueing behind the load's tail.
        cardsReady = true
        // Re-entry guard stamp (Dec 1, 2026 — Funds 15s): a good
        // transactions load arms `refreshIfNeeded()` below, so a
        // revisit within 60s shows the cached cards at once. A
        // failed transactions load never arms it, so a re-entry
        // retries (same rule as `refreshReview()`).
        if transactionsError == nil {
            lastFundsRefreshAt = Date()
        }
    }

    /// Passive re-entry guard (Dec 1, 2026 — Funds 15s, same
    /// pattern as `refreshReview()`'s 60s guard): the Funds tab
    /// is rebuilt on every visit, so without this every visit
    /// paid the full ~40-request reload from skeletons. Now the
    /// shell owns the view model (it survives tab switches — see
    /// `AppShellView.ensureFundsViewModel`) and a revisit within
    /// 60s of a good load shows the cached cards at once.
    /// Pull-to-refresh and every action still call the full
    /// `refresh()`, so a resolve is never hidden by the guard —
    /// and a failed load never arms it, so a re-entry retries.
    /// The all-cards-ready gate is unchanged: on a real reload
    /// the page still shows full skeletons until every card
    /// loads (owner rule — no progressive reveal).
    /// Re-entry decision (owner, Dec 15, 2026): fresh cache
    /// shows real cards at once; a stale cache skeletons until
    /// the reload resolves — never visible-but-dead cards.
    public nonisolated static func reentryShowsSkeleton(cardsReady: Bool, lastRefreshAt: Date?, now: Date) -> Bool {
        guard cardsReady, let lastRefreshAt else { return !cardsReady }
        return now.timeIntervalSince(lastRefreshAt) >= 60
    }

    public func refreshIfNeeded() async {
        if cardsReady, let last = lastFundsRefreshAt, Date().timeIntervalSince(last) < 60 {
            return
        }
        // Owner, Dec 15, 2026: a stale re-entry showed last-known
        // real cards while the reload storm ran — visible but not
        // tappable. Skeleton until the reload resolves and the
        // cards are ready to tap. (Pull-to-refresh and post-action
        // refreshes keep last-known cards: the user is already on
        // the page interacting.)
        if Self.reentryShowsSkeleton(cardsReady: cardsReady, lastRefreshAt: lastFundsRefreshAt, now: Date()) {
            skeletonUntilReveal = true
            if cardsReady {
                cardsReady = false
                eventFundsReady = false
            }
        }
        await refresh(forceHistory: false)
    }

    /// When the Funds page was last fully refreshed with a good
    /// transactions load — the re-entry guard in `refreshIfNeeded()`.
    private var lastFundsRefreshAt: Date?

    /// Review-only refresh (build 30): the Review page lives on
    /// the Transactions tab now, on its own FundsViewModel instance
    /// owned by the shell. It needs the transactions (refund
    /// suggestions are computed from them) plus the review queues —
    /// not the fund/charity/debt loads. The review actions keep
    /// calling the full `refresh()` above, which still includes
    /// the review load, so counts stay fresh after every resolve.
    ///
    /// Speed (Nov 30, 2026): the three independent reads run
    /// together — the old sequence (transactions, then rules, then
    /// the review core, then suggestions) cost four round trips
    /// before the Review page could reveal. Only the refund
    /// suggestions wait for the transactions (they are computed
    /// from them). And a re-entry within 60s of a good load
    /// skips the re-fetch entirely: the Review page is a fresh
    /// page instance on every push, so its `.task` re-ran the
    /// whole waterfall on every entry and the page flashed
    /// skeletons for ~2s even when the data was seconds old
    /// (Abi's Nov 30 video). The resolve actions call this with
    /// `force: true`, never the full `refresh()` — the full
    /// reload (~40 requests, compute-week included) ran behind
    /// every resolve and froze the page after the toast (owner,
    /// Dec 1, 2026 — Separate). A forced review refresh reloads
    /// only what a resolve can have changed (transactions,
    /// rules, the review queues, the suggestions), so a resolve
    /// is never hidden by the guard — and a failed transactions
    /// load never arms it, so a re-entry retries.
    /// The in-flight review refresh (perf, Dec 14, 2026): same
    /// coalescing as `refresh()` above — the Transactions tab
    /// boot, the Review page entry and a resolve's forced
    /// refresh could stack whole-history loads. A non-forced
    /// caller joins the in-flight load; a forced caller (a
    /// resolve just landed) asks for one rerun after it, so it
    /// never reads pre-resolve queues.
    private var refreshReviewTask: Task<Void, Never>?
    private var refreshReviewRerunRequested = false

    public func refreshReview(force: Bool = false) async {
        if let task = refreshReviewTask {
            if force { refreshReviewRerunRequested = true }
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshReview(force: force)
            while self.refreshReviewRerunRequested {
                self.refreshReviewRerunRequested = false
                await self.performRefreshReview(force: true)
            }
            self.refreshReviewTask = nil
        }
        refreshReviewTask = task
        await task.value
    }

    private func performRefreshReview(force: Bool) async {
        isLoading = true
        defer { isLoading = false }
        if !force, reviewLoaded, let last = lastReviewRefreshAt, Date().timeIntervalSince(last) < 60 {
            return
        }
        // Pending first (owner, Dec 15, 2026 — load only what
        // is necessary): the Decided history loads only when
        // the Decided tab is opened (`loadDecidedReview`), so
        // opening Review — and the Transactions badge count,
        // which is pending-only — never pays for decided
        // payments/duplicates/conflicts/split refunds/
        // restorations. Once Decided HAS been opened, a forced
        // refresh reloads it too, so a resolve made from the
        // Decided tab (Change) shows its result at once.
        if force { historyCache.invalidate() }
        async let transactionsLoad: Void = loadTransactions(forceRefresh: force)
        let rulesTask = Task { await loadMerchantRules() }
        async let coreLoad: Void = loadReviewPendingCore(rulesTask: rulesTask)
        async let decidedLoad: Void = loadDecidedReviewCoreIfLoaded()
        await coreLoad
        await transactionsLoad
        if context.isAdmin {
            await loadRefundSuggestions(sharedAliases: await rulesTask.value?.aliases)
        }
        await decidedLoad
        lastReviewRefreshAt = Date()
        reviewLoaded = transactionsError == nil
        if reviewLoaded, !reviewHasLoadedOnce {
            reviewHasLoadedOnce = true
        }
    }

    /// When the review queues were last fully refreshed, and whether
    /// that refresh had a good transactions load behind it — the
    /// re-entry guard in `refreshReview()` above.
    private var lastReviewRefreshAt: Date?
    private var reviewLoaded = false

    /// True once the review queues have loaded successfully at
    /// least once this session (owner, Dec 16, 2026 — the Needs
    /// Review banner bumped the Transactions list down on every
    /// entry): the queues live here in the shell-owned view
    /// model and survive tab switches, but the Transactions
    /// view is rebuilt per entry and its local ready flag reset
    /// with it, so the banner hid until the refresh returned
    /// and then inserted itself above the list. With this flag
    /// the banner renders at once from the known queues
    /// (stale-while-revalidate, like Home's figures) and the
    /// refresh updates it in place. Never unset by a later
    /// failed refresh — the last-known queues stay on screen.
    @Published public private(set) var reviewHasLoadedOnce = false

    /// Whether the Decided history has been loaded in this
    /// session (owner, Dec 15, 2026): false until the Decided
    /// tab is first opened. The Decided tab skeletons while
    /// `decidedReviewLoading` and never paints its empty card
    /// before the first load lands.
    @Published public private(set) var decidedReviewLoaded = false
    @Published public private(set) var decidedReviewLoading = false
    private var decidedReviewTask: Task<Void, Never>?
    private var decidedReviewRerunRequested = false

    /// Load the Decided history — only when the Decided tab
    /// is opened (owner, Dec 15, 2026). Coalesced like
    /// `refreshReview`: a forced caller (a resolve landed
    /// while the load ran) asks for one rerun, so the history
    /// never reads pre-resolve rows. Once loaded, plain calls
    /// return at once; `refreshReview(force:)` keeps it fresh
    /// from then on.
    public func loadDecidedReview(force: Bool = false) async {
        if let task = decidedReviewTask {
            if force { decidedReviewRerunRequested = true }
            await task.value
            return
        }
        if decidedReviewLoaded, !force { return }
        decidedReviewLoading = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadDecidedReviewCore()
            while self.decidedReviewRerunRequested {
                self.decidedReviewRerunRequested = false
                await self.loadDecidedReviewCore()
            }
            self.decidedReviewLoaded = true
            self.decidedReviewLoading = false
            self.decidedReviewTask = nil
        }
        decidedReviewTask = task
        await task.value
    }

    /// The PENDING review queues (build 30; pending-only
    /// since Dec 15, 2026): held refunds, pending duplicates,
    /// P2P items, merchant pairs, rule conflicts, split
    /// refunds — everything the Pending tab and the badge
    /// read, except the refund suggestions (they need the
    /// transactions first and run separately). Two decided
    /// reads stay here because Pending accuracy needs them:
    /// held refunds arrive in one fetch with the pending rows
    /// (the badge counts the pending ones), and the refund
    /// destination decisions tell the suggestions which
    /// refunds are already decided — without them a decided
    /// refund would resurface as pending. Their Decided-tab
    /// transaction rows load with the Decided history.
    /// `rulesTask` is the one rules/aliases fetch the whole
    /// Review load shares (see `loadMerchantRules`); only the
    /// merchant-pairs load waits for it.
    /// For non-admins the queues clear (members never see
    /// review data) and the suggestions must NOT be recomputed —
    /// `refreshReview()` only runs them for admins.
    private func loadReviewPendingCore(rulesTask: Task<(rules: [MerchantRule], aliases: [MerchantAlias])?, Never>) async {
        guard context.isAdmin else {
            heldRefunds = []; pendingDuplicates = []
            duplicateTransactions = [:]; pendingP2PReview = []
            p2pReviewTransactions = [:]; refundSuggestions = []
            merchantPairCandidates = []; merchantPairsError = nil
            ruleConflicts = []; ruleConflictsError = nil
            linkedRefunds = []
            pendingSplitRefundReview = []; splitRefundReviewTransactions = [:]
            decidedRefundDestinations = []
            return
        }
        async let heldLoad: Void = loadHeldRefunds()
        async let pendingDuplicatesLoad: Void = loadPendingDuplicates()
        async let p2pLoad: Void = loadP2PReview()
        async let pairsLoad: Void = loadMerchantPairs(rulesTask: rulesTask)
        async let conflictsLoad: Void = loadRuleConflicts()
        async let splitRefundLoad: Void = loadSplitRefundReview()
        async let decidedRefundDestinationLoad: Void = loadDecidedRefundDestinationItems()
        // Split parts (audit, Dec 1, 2026): the Split Refunds cards
        // read `splitParts` for their "split $X Tzedaka · $Y
        // Spending" line, and this refresh is the Review page's
        // only load — `loadSplits()` used to run only inside
        // `loadCharity()` (full refresh), so opening Review
        // straight from Transactions left the map empty and every
        // split card printed "$0.00 Tzedaka · $0.00 Spending".
        async let splitsLoad: Void = loadSplits()
        await heldLoad
        await pendingDuplicatesLoad
        await p2pLoad
        await pairsLoad
        await conflictsLoad
        await splitRefundLoad
        await decidedRefundDestinationLoad
        await splitsLoad
    }

    /// The DECIDED history (owner, Dec 15, 2026): restorations,
    /// resolved duplicates/P2P/rule conflicts, decided split
    /// refunds, and the decided refund destinations' rows —
    /// loaded only when the Decided tab opens, then kept fresh
    /// by forced review refreshes. Linked refunds and decided
    /// held refunds need no fetch here: both derive from loads
    /// the pending pass already ran (transactions, held rows).
    private func loadDecidedReviewCore() async {
        guard context.isAdmin else {
            restorations = []; resolvedP2PReview = []
            resolvedP2PReviewTransactions = [:]; resolvedDuplicates = []
            resolvedRuleConflicts = []; resolvedRuleConflictsError = nil
            decidedSplitRefundReview = []; decidedSplitRefundReviewTransactions = [:]
            decidedRefundDestinationTransactions = [:]
            return
        }
        async let restorationsLoad: Void = loadRestorations()
        async let resolvedDuplicatesLoad: Void = loadResolvedDuplicates()
        async let resolvedP2PLoad: Void = loadResolvedP2PReview()
        async let resolvedConflictsLoad: Void = loadResolvedRuleConflicts()
        async let decidedSplitRefundLoad: Void = loadDecidedSplitRefundReview()
        // Owner, Dec 16, 2026: a destination decided from the
        // Home popup never appeared here — this load only fetched
        // transactions for the decisions already in memory, and
        // the Decided tab's loaded flag kept it from re-asking.
        // Reload the decisions first, then their rows.
        await loadDecidedRefundDestinationItems()
        async let decidedRefundDestinationRowsLoad: Void = loadDecidedRefundDestinationTransactions()
        await restorationsLoad
        await resolvedDuplicatesLoad
        await resolvedP2PLoad
        await resolvedConflictsLoad
        await decidedSplitRefundLoad
        await decidedRefundDestinationRowsLoad
    }

    /// The pending queues plus their suggestions, for the full
    /// `refresh()` (the transactions are already loaded by then,
    /// so the suggestions can run right after the core). The
    /// Decided history rides along only once it has been
    /// opened — a full refresh never pays for it unasked.
    private func loadReviewIfNeeded(rulesTask: Task<(rules: [MerchantRule], aliases: [MerchantAlias])?, Never>) async {
        guard loadsReviewOnRefresh else { return }
        await loadReview(rulesTask: rulesTask)
    }

    private func loadReview(rulesTask: Task<(rules: [MerchantRule], aliases: [MerchantAlias])?, Never>) async {
        async let decidedLoad: Void = loadDecidedReviewCoreIfLoaded()
        await loadReviewPendingCore(rulesTask: rulesTask)
        if context.isAdmin {
            await loadRefundSuggestions(sharedAliases: await rulesTask.value?.aliases)
        }
        await decidedLoad
    }

    /// The Decided history, only once it has been opened —
    /// refreshes never pay for it unasked (Dec 15, 2026).
    private func loadDecidedReviewCoreIfLoaded() async {
        if decidedReviewLoaded { await loadDecidedReviewCore() }
    }

    private func loadRestorations() async {
        do {
            restorations = try await context.client.postgrest.restorationEntries(householdId: context.householdId)
            restorationsError = nil
        } catch {
            restorations = []
            restorationsError = "Could not load restorations. Try again."
        }
    }

    private func loadHeldRefunds() async {
        do {
            heldRefunds = try await context.client.postgrest.heldRefunds(householdId: context.householdId)
            heldError = nil
        } catch {
            heldRefunds = []
            heldError = "Could not load held refunds. Try again."
        }
    }

    private func loadPendingDuplicates() async {
        do {
            let candidates = try await context.client.postgrest.pendingDuplicateCandidates(householdId: context.householdId)
            pendingDuplicates = candidates
            duplicatesError = nil
            let ids = Array(Set(candidates.flatMap { [$0.canonicalTransactionId, $0.duplicateTransactionId] }))
            if !ids.isEmpty {
                // The model's full column list: a list missing a
                // non-optional field cannot decode (same reason
                // as refundRows).
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                duplicateTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                duplicateTransactions = [:]
            }
        } catch {
            pendingDuplicates = []
            duplicateTransactions = [:]
            duplicatesError = "Could not load possible duplicates. Try again."
        }
    }

    private func loadResolvedDuplicates() async {
        do {
            resolvedDuplicates = try await context.client.postgrest.resolvedDuplicateCandidates(householdId: context.householdId)
            resolvedError = nil
        } catch {
            resolvedDuplicates = []
            resolvedError = "Could not load resolved duplicates. Try again."
        }
    }

    /// Merchant rename rules for the Activity feeds (build 41):
    /// best-effort, like the ingestion path — on any error the
    /// feeds proceed with no rules (raw names, as today).
    /// Merchant rules + aliases, fetched once and shared
    /// (owner, Dec 15, 2026 — load only what is necessary):
    /// the Review load used to fetch this pair THREE times —
    /// here, again inside the merchant-pairs load, and the
    /// aliases a third time inside refund suggestions. The
    /// fetched pair now returns to the caller so pairs and
    /// suggestions compute from the same read. Nil when
    /// either read failed: the published lists keep the
    /// semantics below (rules clear, aliases keep last-known),
    /// and the Review sections that need fresh rules/aliases
    /// show their error state instead of computing from a
    /// partial read.
    @discardableResult
    private func loadMerchantRules() async -> (rules: [MerchantRule], aliases: [MerchantAlias])? {
        async let rulesLoad = context.client.postgrest.merchantRules(householdId: context.householdId)
        async let aliasesLoad = context.client.postgrest.merchantAliases(householdId: context.householdId)
        let aliases = try? await aliasesLoad
        do {
            merchantRules = try await rulesLoad
            // The icon resolver reads the rules synchronously
            // (the rule's icon survives a rename — owner, Dec 1,
            // 2026, merchant icons), so hand them over as soon
            // as they land.
            TransactionIconLookup.setRuleIconRules(merchantRules)
            // The aliases ride the same load (owner, Dec 2, 2026
            // — display follows aliases): one round trip for
            // both, and the two can never drift apart. A failed
            // aliases read leaves the previous list, like the
            // rules below.
            if let aliases {
                merchantAliases = aliases
                return (rules: merchantRules, aliases: aliases)
            }
            return nil
        } catch {
            merchantRules = []
            return nil
        }
    }

    /// Event spending funds (owner, Nov 28, 2026 — core):
    /// best-effort, like the expenses — on any error the list
    /// reads empty rather than failing the page (the table may
    /// not exist yet on an old server; the load then throws and
    /// the section is empty). Owner, Nov 29, 2026: the failure
    /// is now RECORDED (`eventFundsError`) so the section shows
    /// the error + a retry instead of the empty "Add New Fund"
    /// state — a failed fetch looks exactly like "no funds".
    /// When the event funds last loaded successfully — the
    /// on-appear guard in `refreshEventFunds()` below.
    private var lastEventFundsLoadAt: Date?

    /// On-appear freshness (owner, Dec 15, 2026 — build 166:
    /// cards not tappable right away): a section that loaded
    /// seconds ago is fresh; re-fetching it on every Funds
    /// appearance flipped `eventFundsReady` off (section
    /// skeleton + layout shift) and published a burst of
    /// assignments over the just-revealed cards, so the first
    /// tap queued behind it. Same 60s window as the page's
    /// re-entry guard.
    public nonisolated static func eventFundsAreFresh(ready: Bool, lastLoadAt: Date?, now: Date) -> Bool {
        guard ready, let lastLoadAt else { return false }
        return now.timeIntervalSince(lastLoadAt) < 60
    }

    private func loadEventFunds() async {
        defer { eventFundsReady = true }
        do {
            eventFunds = try await context.client.postgrest.eventFunds(householdId: context.householdId)
            lastEventFundsLoadAt = Date()
            applyStoredEventFundOrder()
            // Remember how many active funds there are, so the
            // section's loading skeleton can show one card skeleton
            // per fund (owner, Nov 29, 2026 — the loading state
            // must mirror the loaded state per user).
            UserDefaults.standard.set(activeEventFunds.count, forKey: activeEventFundCountKey)
            eventFundsError = nil
        } catch {
            eventFunds = []
            eventFundsError = "Could not load spending funds. Try again."
        }
    }

    /// The last-known active Spending-fund count, per household —
    /// the Funds section's loading skeleton shows one card skeleton
    /// per fund, so it mirrors the loaded page. Defaults to 1
    /// (the common case: one fund) until the first successful load
    /// records the real count; a user with no funds sees one card
    /// skeleton once, then the count is 0 and the skeleton is gone.
    private var activeEventFundCountKey: String {
        "hb-spending-fund-count-\(context.householdId.uuidString)"
    }

    public var lastKnownActiveEventFundCount: Int {
        let stored = UserDefaults.standard.integer(forKey: activeEventFundCountKey)
        // `integer(forKey:)` returns 0 both when nothing is stored
        // and when 0 was stored — but a stored 0 means "no funds",
        // and an unstored key means "never loaded". Tell them apart
        // by presence: absent → default 1; present → the stored
        // count (including 0).
        if UserDefaults.standard.object(forKey: activeEventFundCountKey) == nil {
            return 1
        }
        return stored
    }

    /// The user's Spending-fund order, per household (owner, Nov
    /// 29, 2026 — the Spending fund cards are reorderable among
    /// themselves in their own section, like the four regular
    /// funds): the ordered fund ids, stored in UserDefaults —
    /// the same pattern as the regular funds' `hb-fund-order`
    /// (FundsView). The server has no order column; the fetch
    /// returns newest first, and this re-sorts it into the
    /// stored order. Funds not in the stored list (newly created,
    /// or created on another device) go first, in fetched order,
    /// so a new fund still appears at once; ids for funds that
    /// no longer exist drop out of the stored list.
    private var eventFundOrderKey: String {
        "hb-event-fund-order-\(context.householdId.uuidString)"
    }

    private func saveEventFundOrder() {
        UserDefaults.standard.set(eventFunds.map(\.id.uuidString), forKey: eventFundOrderKey)
    }

    private func applyStoredEventFundOrder() {
        guard let raw = UserDefaults.standard.array(forKey: eventFundOrderKey) as? [String], !raw.isEmpty else { return }
        let storedIds = raw.compactMap { UUID(uuidString: $0) }
        guard !storedIds.isEmpty else { return }
        let byId = Dictionary(uniqueKeysWithValues: eventFunds.map { ($0.id, $0) })
        let ordered = storedIds.compactMap { byId[$0] }
        let unlisted = eventFunds.filter { !storedIds.contains($0.id) }
        eventFunds = unlisted + ordered
        // Drop ids for funds that no longer exist, so the stored
        // list never accumulates stale entries.
        UserDefaults.standard.set(eventFunds.map(\.id.uuidString), forKey: eventFundOrderKey)
    }

    /// Move one Spending fund to another's slot (the drop
    /// delegate's live reorder, like the regular funds): the
    /// order saves at once, so it survives the next fetch.
    public func moveEventFund(from draggedId: UUID, to targetId: UUID) {
        guard let from = eventFunds.firstIndex(where: { $0.id == draggedId }),
              let to = eventFunds.firstIndex(where: { $0.id == targetId }),
              from != to else { return }
        eventFunds = FundOrderMove.moved(eventFunds, from: from, to: to)
        saveEventFundOrder()
    }

    /// Reload just the event funds (owner, Nov 29, 2026): the
    /// retry after a failed load, and the refresh when the Funds
    /// tab appears — the Funds view model loads once in `.task`,
    /// so without this a fund created on another device (or a
    /// load that failed the first time) would sit stale until a
    /// pull-to-refresh or restart. The section shows its
    /// skeleton while the reload runs.
    /// Targeted post-mutation refresh (owner, Dec 15, 2026 —
    /// load only what is necessary; extends the Dec 15
    /// event-fund/expense pattern, where the full `refresh()`
    /// behind every fund save/end/delete froze the page after
    /// the toast): reload ONLY the load groups in `scope` —
    /// the ones the mutation's RPC can have moved —
    /// concurrently, last-known values staying on screen (no
    /// skeleton flash, `cardsReady` untouched). Every fund
    /// action names its scope at the call site; the recompute
    /// pass names `FundsRefreshScope.afterWeekRecompute`.
    /// Week math still recomputes through `onWeekMathChanged`
    /// where wired — this reload shows the mutation's own
    /// figures at once, the recompute pass then shows the
    /// rewritten closes. A targeted reload never arms the 60s
    /// re-entry guard (it is not a full load).
    ///
    /// Coalescing, same rule as `refresh()`: a caller arriving
    /// while a targeted reload runs unions its scope into ONE
    /// rerun after it, so a post-mutation reload never joins a
    /// pre-mutation read and a burst costs at most two passes.
    private var targetedRefreshTask: Task<Void, Never>?
    private var targetedRefreshRerunScope: FundsRefreshScope = []

    public func refreshTargeted(_ scope: FundsRefreshScope) async {
        guard !scope.isEmpty else { return }
        if let task = targetedRefreshTask {
            targetedRefreshRerunScope.formUnion(scope)
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            var next = scope
            repeat {
                self.targetedRefreshRerunScope = []
                await self.performTargetedRefresh(next)
                next = self.targetedRefreshRerunScope
            } while !next.isEmpty
            self.targetedRefreshTask = nil
        }
        targetedRefreshTask = task
        await task.value
    }

    private func performTargetedRefresh(_ scope: FundsRefreshScope) async {
        // Independent groups start together. Charity assembly
        // derives from the transactions and split parts, so it
        // runs after those two land when they are in scope.
        var loads: [Task<Void, Never>] = []
        if scope.contains(.fund) { loads.append(Task { await loadFund() }) }
        if scope.contains(.topups) { loads.append(Task { await loadTopups() }) }
        if scope.contains(.savings) { loads.append(Task { await loadSavings() }) }
        if !scope.intersection(.allowance).isEmpty {
            loads.append(Task { await loadAllowance(scope: scope) })
        }
        if !scope.intersection(.debt).isEmpty {
            loads.append(Task { await loadDebt(scope: scope) })
        }
        if scope.contains(.merchantRules) {
            loads.append(Task { _ = await loadMerchantRules() })
        }
        if scope.contains(.expenses) { loads.append(Task { await loadExpenses() }) }
        if scope.contains(.eventFunds) { loads.append(Task { await loadEventFunds() }) }
        if scope.contains(.calculatorIncome) {
            loads.append(Task { await loadCalculatorIncome() })
        }
        if scope.contains(.transactions) { historyCache.invalidate(); await loadTransactions(forceRefresh: true) }
        // With no cached charity inputs, loadCharityParts falls
        // back to the full charity load, which reads the splits
        // itself — don't fetch them twice.
        let charityWillFullLoad = charityInputs == nil
            && !scope.intersection(Self.charityScopeBits).isEmpty
        if scope.contains(.splits), !charityWillFullLoad { await loadSplits() }
        await loadCharityParts(scope: scope)
        for load in loads { await load.value }
    }

    public func refreshEventFunds(force: Bool = false) async {
        // Perf (Dec 14, 2026): a full refresh already loads the
        // event funds — the Funds tab's onAppear firing this
        // alongside it was a duplicate fetch (and flipping
        // `eventFundsReady` off flashed the section skeleton
        // over cards the refresh was about to reveal).
        guard refreshTask == nil else { return }
        // Build 166 first-tap fix: the on-appear call also ran
        // on EVERY re-entry with fresh data — section skeleton,
        // layout shift and a publish burst over revealed cards
        // while the owner tapped. Fresh (<60s) data is left
        // alone; the error retry passes `force: true`.
        if !force, Self.eventFundsAreFresh(
            ready: eventFundsReady, lastLoadAt: lastEventFundsLoadAt, now: Date()) {
            return
        }
        eventFundsReady = false
        eventFundsError = nil
        await loadEventFunds()
    }

    /// Recurring expenses (build 67): best-effort, like the
    /// merchant rules — on any error the list reads empty rather
    /// than failing the page (the table may not exist yet on an
    /// old server; the load then throws and the list is empty).
    private func loadExpenses() async {
        defer { expensesReady = true }
        do {
            expenses = try await context.client.postgrest.recurringExpenses(householdId: context.householdId)
        } catch {
            expenses = []
        }
    }

    /// Whole history through the shared cache (speed, Dec 15,
    /// 2026): one fetch serves Funds, Review and Transactions.
    /// The cache's canonical order is date desc / created_at
    /// desc; this screen historically read date desc / id desc,
    /// so its copy is re-sorted to that exact order — visible
    /// list order (Trash, charity gifts) never changes, and
    /// sorting a few hundred rows is free next to the fetch it
    /// replaces.
    private func loadTransactions(forceRefresh: Bool) async {
        do {
            let entry = try await historyCache.history(
                householdId: context.householdId,
                forceRefresh: forceRefresh
            ) { [context] in
                try await context.client.postgrest.allTransactions(householdId: context.householdId)
            }
            allTransactions = entry.rows.sorted {
                ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString)
            }
            transactionsError = nil
        } catch {
            allTransactions = []
            transactionsError = userMessage(for: error)
        }
    }

    private func loadFund() async {
        do {
            // The three reads are independent — fetch them together
            // (owner, Nov 16, 2026 — build 38: the old sequential
            // awaits made this card slower than it needs to be).
            async let ledger = context.client.postgrest.fundLedger(householdId: context.householdId)
            async let releases = context.client.postgrest.surplusReleases(householdId: context.householdId)
            async let shortfall = context.client.postgrest.fundShortfallCents(householdId: context.householdId)
            let ledgerRows = try await ledger
            fundLedger = ledgerRows
            fundSummary = FundSummary.compute(ledger: ledgerRows, releases: try await releases, shortfallCents: try await shortfall)
            fundError = nil
        } catch {
            fundSummary = nil
            fundLedger = []
            fundError = "Could not load fund balances. Try again."
        }
    }

    private func loadTopups() async {
        guard context.isAdmin else { topups = []; topupsError = nil; return }
        do {
            topups = try await context.client.postgrest.fundTopups(householdId: context.householdId)
            topupsError = nil
        } catch {
            topups = []
            topupsError = "Could not load money added. Try again."
        }
    }

    /// The charity summary's fetched inputs, cached at the
    /// last full `loadCharity()` (owner, Dec 15, 2026 —
    /// targeted refresh): a charity mutation reloads only the
    /// input it moved (income, settings, given, cash gifts,
    /// decided inputs, surplus notices) and reassembles the
    /// summary from the rest, instead of refetching all nine
    /// reads behind every donation. The derivation from
    /// transactions/splits always runs fresh at assembly, so
    /// a transaction change reassembles exactly.
    private struct CharityInputs {
        var committedCents: Int
        var defaultRateBp: Int
        var givenAmountsCents: Int
        var cashGiftRows: [CharityCashGift]
        var decidedSplitItems: [SplitRefundReviewItem]
        var refundDecisions: [RefundDestinationDecision]
        var surplusNotices: [SurplusNotice]
    }
    private var charityInputs: CharityInputs?

    /// Assemble the summary from fetched inputs + the current
    /// transactions/split parts — the exact derivation the
    /// full load always ran (split Tzedaka parts fold into
    /// Given/Pending; decided split refunds come back off;
    /// refund/surplus credits raise Available).
    private func assembleCharitySummary(_ inputs: CharityInputs) -> CharitySummary {
        let charityRows = allTransactions.filter { $0.kind == .charity && !$0.excluded && $0.date >= MoneyFormat.dataFloor }
        // Split Tzedaka parts (owner, Dec 1, 2026): the
        // whole-history server queries only see kind='charity'
        // rows, so the parts on split purchases are added here
        // — verified parts to Given, provisional parts to
        // Pending. Only charge rows are read here, so a
        // kind='charity' row can never be counted twice (once
        // by the server query, once by its parts).
        let splitTotals = SplitMath.charityTotals(
            transactions: allTransactions.filter { $0.kind == .charge },
            splits: splitParts)
        // Decided Tzedaka refunds (audit, Dec 1, 2026): a refund
        // on a split purchase decided to come off Tzedaka
        // reduces what the split gave — the Tzedaka part counts
        // as given/pending above, so the decided refund comes
        // back off it, capped at the purchase's Tzedaka part
        // (the decide RPC does not validate the fit). Verified
        // splits come off Given, provisional splits off
        // Pending; a pending (undecided) refund changes nothing
        // yet.
        var decidedTzedakaGivenCents = 0
        var decidedTzedakaPendingCents = 0
        let byId = Dictionary(uniqueKeysWithValues: allTransactions.map { ($0.id, $0) })
        for item in inputs.decidedSplitItems where item.decidedDestination == .tzedaka {
            guard let purchase = byId[item.splitTransactionId],
                  !purchase.isInTrash, purchase.state != .reversed,
                  purchase.date >= SplitMath.dataFloorDate else { continue }
            let tzedakaPart = (splitParts[item.splitTransactionId] ?? [])
                .filter { $0.destination == .tzedaka }
                .reduce(0) { $0 + $1.amountCents }
            let reduction = min(item.amountCents, tzedakaPart)
            if purchase.state == .verified {
                decidedTzedakaGivenCents += reduction
            } else if purchase.state == .provisional {
                decidedTzedakaPendingCents += reduction
            }
        }
        // Refund destination credit (owner, Dec 9, 2026): a
        // dismissed refund decided to Tzedaka puts the money
        // back — it increases Available.
        var refundTzedakaCreditCents = 0
        for decision in inputs.refundDecisions where decision.destination == .tzedaka {
            guard let refund = byId[decision.refundId],
                  !refund.isInTrash, refund.state != .reversed else { continue }
            refundTzedakaCreditCents += abs(refund.amountCents)
        }
        // Surplus credit (owner, Dec 9, 2026): a released
        // surplus sent to Tzedaka puts the money back — it
        // increases Available, like a refund decided to
        // Tzedaka. App-side only (Tzedaka has no server money
        // row). ALL notices count, dismissed or not —
        // dismissal only hides the banner; the credit must
        // survive it.
        let surplusTzedakaCreditCents = SurplusNotice.tzedakaCreditCents(inputs.surplusNotices)
        // Refund linked to a charity purchase: shared
        // CharityRefundMath (Home/widget net the same).
        let charityRefund = CharityRefundMath.reductions(transactions: allTransactions)
        let charityRefundGivenCents = charityRefund.givenCents
        let charityRefundPendingCents = charityRefund.pendingCents
        // Given counts only verified gifts; pending gifts count once
        // they post (live.js:3814-3820) — but they come off
        // Available immediately (owner, Nov 22, 2026 — build 60):
        // Available is committed − given − pending, Total
        // unchanged. Cash gifts given off-card (build 40) are
        // NOT transaction rows, so their sum is added to Given
        // here.
        return CharitySummary(
            committedCents: inputs.committedCents,
            givenCents: inputs.givenAmountsCents + inputs.cashGiftRows.reduce(0) { $0 + $1.amountCents } + splitTotals.givenCents - decidedTzedakaGivenCents - charityRefundGivenCents,
            pendingGiftCents: charityRows.filter { $0.state == .provisional }.reduce(0) { $0 + $1.amountCents } + splitTotals.pendingCents - decidedTzedakaPendingCents - charityRefundPendingCents,
            defaultRateBp: inputs.defaultRateBp,
            cashGiftCents: inputs.cashGiftRows.reduce(0) { $0 + $1.amountCents },
            refundCreditCents: refundTzedakaCreditCents,
            surplusCreditCents: surplusTzedakaCreditCents
        )
    }

    private func loadCharity(historyTask: Task<Void, Never>? = nil) async {
        // The six reads are independent — fetch them together
        // (Dec 1, 2026 — Funds 15s: the old shape ran them as a
        // five-deep waterfall — splits, then the trio, then cash
        // gifts, then the income history — so the Tzedaka card
        // waited on five sequential round trips after the
        // transactions landed. The summary still assembles only
        // once every read has landed, so the figures are
        // identical; only the waiting is gone). The summary
        // derives from the already-loaded transactions (refresh()
        // loads those first). The split parts fold into Given /
        // Pending below (owner, Dec 1, 2026); the splits read is
        // best-effort — a failed read leaves the map empty and
        // the parts read as $0.
        async let splitsLoad: Void = loadSplits()
        async let income = context.client.postgrest.activeCharityIncome(householdId: context.householdId)
        async let settings = context.client.postgrest.charitySettings(householdId: context.householdId)
        async let given = context.client.postgrest.verifiedCharityGiftAmounts(householdId: context.householdId)
        async let cashGiftsLoad = loadCharityCashGifts()
        async let historyLoad = loadCharityIncomeHistory()
        // The decided inputs + surplus notices ride along
        // concurrently too (Dec 15, 2026): they used to run as
        // three sequential best-effort reads after the trio,
        // adding round trips to the card's reveal. Same
        // best-effort semantics — a failed read is an empty
        // list, never a failed summary.
        async let decidedSplitLoad = (try? await context.client.postgrest.decidedSplitRefundReviewItems(householdId: context.householdId)) ?? []
        async let refundDecisionsLoad = (try? await context.client.postgrest.refundDestinationDecisions(householdId: context.householdId)) ?? []
        async let surplusNoticesLoad = (try? await context.client.postgrest.surplusNotices(householdId: context.householdId)) ?? []
        do {
            await splitsLoad
            // Assembly reads allTransactions (Dec 31, 2026):
            // when the caller overlapped this load with the
            // history fetch, wait for it here — after this
            // load's own fetches, before any figure is built.
            if let historyTask { await historyTask.value }
            let incomeRows = try await income
            let settingsValue = try await settings
            let givenAmounts = try await given
            let cashGiftRows = await cashGiftsLoad
            let inputs = CharityInputs(
                committedCents: incomeRows.filter { $0.status == "active" }.reduce(0) { $0 + $1.committedCents },
                defaultRateBp: settingsValue?.defaultRateBp ?? 1000,
                givenAmountsCents: givenAmounts.reduce(0, +),
                cashGiftRows: cashGiftRows,
                decidedSplitItems: await decidedSplitLoad,
                refundDecisions: await refundDecisionsLoad,
                surplusNotices: await surplusNoticesLoad
            )
            charityInputs = inputs
            charitySummary = assembleCharitySummary(inputs)
            charityCashGifts = cashGiftRows
            charitySettings = settingsValue
            charityError = nil
            let history = await historyLoad
            charityIncome = history.rows
            charityIncomeError = history.error
        } catch {
            charitySummary = nil
            charitySettings = nil
            charityCashGifts = []
            charityInputs = nil
            charityError = "Could not load charity. Try again."
            // The history still lands (as before — the old shape
            // fetched it after the catch too), so a failed summary
            // never leaves a stale income list behind.
            let history = await historyLoad
            charityIncome = history.rows
            charityIncomeError = history.error
        }
    }

    /// Targeted charity reload (owner, Dec 15, 2026): fetch
    /// only the inputs `scope` names, update the cached
    /// inputs, reassemble. With no cached inputs (never
    /// loaded, or the full load failed) this falls back to
    /// the full `loadCharity()` — a partial figure is never
    /// assembled from missing inputs. Core reads (income /
    /// settings / given) failing sets the error state, like
    /// the full load; the best-effort reads (cash gifts,
    /// decided inputs, notices) keep their last-known values
    /// on failure, never blanking a figure that was right.
    private static let charityScopeBits: FundsRefreshScope = [
        .charityIncome, .charitySettings, .charityGiven,
        .charityCashGifts, .charitySurplusCredit,
        .charityDecidedInputs, .charityReassemble,
    ]

    private func loadCharityParts(scope: FundsRefreshScope) async {
        guard !scope.intersection(Self.charityScopeBits).isEmpty else { return }
        guard var inputs = charityInputs else {
            await loadCharity()
            return
        }
        let incomeTask = scope.contains(.charityIncome)
            ? Task { try await context.client.postgrest.activeCharityIncome(householdId: context.householdId) }
            : nil
        let historyTask = scope.contains(.charityIncome)
            ? Task { await loadCharityIncomeHistory() } : nil
        let settingsTask = scope.contains(.charitySettings)
            ? Task { try await context.client.postgrest.charitySettings(householdId: context.householdId) }
            : nil
        let givenTask = scope.contains(.charityGiven)
            ? Task { try await context.client.postgrest.verifiedCharityGiftAmounts(householdId: context.householdId) }
            : nil
        let cashTask = scope.contains(.charityCashGifts)
            ? Task { try? await context.client.postgrest.charityCashGifts(householdId: context.householdId) }
            : nil
        let decidedSplitTask = scope.contains(.charityDecidedInputs)
            ? Task { try? await context.client.postgrest.decidedSplitRefundReviewItems(householdId: context.householdId) }
            : nil
        let refundDecisionsTask = scope.contains(.charityDecidedInputs)
            ? Task { try? await context.client.postgrest.refundDestinationDecisions(householdId: context.householdId) }
            : nil
        let noticesTask = scope.contains(.charitySurplusCredit)
            ? Task { try? await context.client.postgrest.surplusNotices(householdId: context.householdId) }
            : nil
        var coreFailed = false
        if let incomeTask {
            do {
                let incomeRows = try await incomeTask.value
                inputs.committedCents = incomeRows.filter { $0.status == "active" }.reduce(0) { $0 + $1.committedCents }
            } catch { coreFailed = true }
        }
        if let settingsTask {
            do {
                let settingsValue = try await settingsTask.value
                charitySettings = settingsValue
                inputs.defaultRateBp = settingsValue?.defaultRateBp ?? 1000
            } catch { coreFailed = true }
        }
        if let givenTask {
            do {
                inputs.givenAmountsCents = try await givenTask.value.reduce(0, +)
            } catch { coreFailed = true }
        }
        if let cashTask, let rows = await cashTask.value {
            inputs.cashGiftRows = rows
            charityCashGifts = rows
        }
        if let decidedSplitTask, let items = await decidedSplitTask.value {
            inputs.decidedSplitItems = items
        }
        if let refundDecisionsTask, let decisions = await refundDecisionsTask.value {
            inputs.refundDecisions = decisions
        }
        if let noticesTask, let notices = await noticesTask.value {
            inputs.surplusNotices = notices
        }
        if let historyTask {
            let history = await historyTask.value
            // A failed history read keeps the last-known rows
            // (the error line shows); a good read replaces them.
            if history.error == nil { charityIncome = history.rows }
            charityIncomeError = history.error
        }
        charityInputs = inputs
        charitySummary = assembleCharitySummary(inputs)
        charityError = coreFailed ? "Could not load charity. Try again." : nil
    }

    /// Load ONLY the charity settings (owner, Dec 15, 2026):
    /// the Add-transaction income step's throwaway view model
    /// needs the household's real default rate for its preview
    /// — it used to pay the full refresh (whole history, every
    /// card, review queues) for that one row. `cardsReady`
    /// flips so the form's skeleton gate resolves either way:
    /// a failed read leaves the 10% fallback, exactly as the
    /// full refresh's failure did, and the save itself still
    /// uses the server's default rate.
    public func loadCharitySettingsOnly() async {
        charitySettings = try? await context.client.postgrest.charitySettings(householdId: context.householdId)
        cardsReady = true
    }

    /// Cash gifts (build 40): fault-tolerant — if the
    /// charity_cash_gifts table does not exist yet (the SQL not
    /// applied), the fetch throws and the gifts read as empty
    /// rather than failing the whole charity summary (the
    /// old-server pattern: the card still loads, cash gifts just
    /// show as $0 until the migration lands).
    private func loadCharityCashGifts() async -> [CharityCashGift] {
        do {
            return try await context.client.postgrest.charityCashGifts(householdId: context.householdId)
        } catch {
            return []
        }
    }

    /// Charity income history (admin only): the rows + the error
    /// string, so the parallel load in `loadCharity()` can assign
    /// both at once. Non-admins get an empty list and no error,
    /// exactly as the old guarded fetch did.
    private func loadCharityIncomeHistory() async -> (rows: [CharityIncome], error: String?) {
        guard context.isAdmin else { return ([], nil) }
        do {
            return (try await context.client.postgrest.charityIncomeHistory(householdId: context.householdId), nil)
        } catch {
            return ([], "Could not load income. Try again.")
        }
    }

    private func loadSavings() async {
        defer { savingsReady = true }
        do {
            savings = try await context.client.postgrest.savingsLedger(householdId: context.householdId)
            savingsError = nil
        } catch {
            savings = []
            savingsError = "Could not load savings. Try again."
        }
    }

    /// Pending P2P review items (owner, Nov 30, 2026 — P2P review
    /// queue, layer 2): payments that look like person-to-person
    /// transfers, flagged once at ingest for a human tap. The
    /// items carry only the transaction id — the rows are fetched
    /// by id with the model's column list, the same way loadDuplicates fetches its
    /// sides. Silent when empty: an empty queue is not an error.
    private func loadP2PReview() async {
        do {
            let items = try await context.client.postgrest.pendingP2PReviewItems(householdId: context.householdId)
            pendingP2PReview = items
            p2pReviewError = nil
            let ids = items.map { $0.transactionId }
            if !ids.isEmpty {
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                p2pReviewTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                p2pReviewTransactions = [:]
            }
        } catch {
            pendingP2PReview = []
            p2pReviewTransactions = [:]
            p2pReviewError = "Could not load payments to people. Try again."
        }
    }

    /// Decided P2P payments (owner, Nov 30, 2026 — Decided
    /// Payments): the answers already given, newest first, with
    /// their rows — the same shape as loadP2PReview above, so the
    /// Review page can list them and offer Change on each. Silent
    /// when empty: no decisions yet is not an error.
    private func loadResolvedP2PReview() async {
        do {
            let items = try await context.client.postgrest.resolvedP2PReviewItems(householdId: context.householdId)
            resolvedP2PReview = items
            resolvedP2PReviewError = nil
            let ids = items.map { $0.transactionId }
            if !ids.isEmpty {
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                resolvedP2PReviewTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                resolvedP2PReviewTransactions = [:]
            }
        } catch {
            resolvedP2PReview = []
            resolvedP2PReviewTransactions = [:]
            resolvedP2PReviewError = "Could not load decided payments. Try again."
        }
    }

    /// Load the household's split parts into `splitParts` (owner,
    /// Dec 1, 2026). Best-effort, like the other supporting loads:
    /// a failed read leaves the map empty — the Tzedaka parts
    /// then read as $0 until the server half lands, never a
    /// failed card.
    private func loadSplits() async {
        do {
            let rows = try await context.client.postgrest.splitAllocations(householdId: context.householdId)
            var map: [UUID: [SplitAllocation]] = [:]
            for row in rows {
                map[row.transactionId, default: []].append(row)
            }
            for key in map.keys {
                map[key] = map[key]?.sorted { $0.sortOrder < $1.sortOrder }
            }
            splitParts = map
        } catch {
            splitParts = [:]
        }
    }

    /// Pending split-refund reviews (owner, Dec 1, 2026): refunds
    /// on split charges awaiting a human tap — which part the
    /// refund comes off. Same shape as loadP2PReview above, but
    /// both sides are fetched: the refund row and the split
    /// purchase it came from, so the card can show the parts.
    private func loadSplitRefundReview() async {
        do {
            let items = try await context.client.postgrest.pendingSplitRefundReviewItems(householdId: context.householdId)
            pendingSplitRefundReview = items
            splitRefundReviewError = nil
            let ids = Array(Set(items.flatMap { [$0.refundTransactionId, $0.splitTransactionId] }))
            if !ids.isEmpty {
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                splitRefundReviewTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                splitRefundReviewTransactions = [:]
            }
        } catch {
            pendingSplitRefundReview = []
            splitRefundReviewTransactions = [:]
            splitRefundReviewError = "Could not load split refunds to review. Try again."
        }
    }

    /// Decided split refunds (owner, Dec 1, 2026): the answers
    /// already given, newest first, listed read-only — same shape
    /// as the pending load above.
    private func loadDecidedSplitRefundReview() async {
        do {
            let items = try await context.client.postgrest.decidedSplitRefundReviewItems(householdId: context.householdId)
            decidedSplitRefundReview = items
            decidedSplitRefundReviewError = nil
            let ids = Array(Set(items.flatMap { [$0.refundTransactionId, $0.splitTransactionId] }))
            if !ids.isEmpty {
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                decidedSplitRefundReviewTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                decidedSplitRefundReviewTransactions = [:]
            }
        } catch {
            decidedSplitRefundReview = []
            decidedSplitRefundReviewTransactions = [:]
            decidedSplitRefundReviewError = "Could not load decided split refunds. Try again."
        }
    }

    /// Decided refund destination ITEMS (owner, Dec 9, 2026 —
    /// refund choose-category; split Dec 15, 2026): where each
    /// dismissed refund's money went. The items load with the
    /// PENDING queues because the refund suggestions must
    /// exclude already-decided refunds — without them a
    /// decided refund resurfaces as pending and inflates the
    /// badge. Only the items: their transaction rows are
    /// Decided-tab history and load with it (below).
    private func loadDecidedRefundDestinationItems() async {
        do {
            decidedRefundDestinations = try await context.client.postgrest.refundDestinationDecisions(householdId: context.householdId)
            decidedRefundDestinationError = nil
        } catch {
            decidedRefundDestinations = []
            decidedRefundDestinationError = "Could not load decided refund destinations. Try again."
        }
    }

    /// The decided refund destinations' transaction rows —
    /// Decided-tab history, loaded only when Decided opens
    /// (Dec 15, 2026). Reads the items the pending pass
    /// already fetched; a failed row read clears the rows
    /// (the Decided tab shows the section error, never stale
    /// rows), like the combined load did.
    private func loadDecidedRefundDestinationTransactions() async {
        do {
            let ids = Array(Set(decidedRefundDestinations.map { $0.refundId }))
            if !ids.isEmpty {
                let rows: [Transaction] = try await context.client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                decidedRefundDestinationTransactions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            } else {
                decidedRefundDestinationTransactions = [:]
            }
        } catch {
            decidedRefundDestinationTransactions = [:]
            decidedRefundDestinationError = "Could not load decided refund destinations. Try again."
        }
    }

    /// Answer one split refund via `decide_split_refund_review`:
    /// which part the refund comes off — Spending or Tzedaka.
    /// Optimistic, like resolveP2PReview: the card leaves the
    /// pending list and the success toast shows AT ONCE, the RPC
    /// runs in the background, and the refresh follows it; only
    /// a failure brings the card back (at its old spot) with the
    /// error. The synchronous removal is the double-tap guard —
    /// a second tap finds the item already gone.
    public func resolveSplitRefundReview(_ item: SplitRefundReviewItem, destination: SplitDestination) async {
        guard let index = pendingSplitRefundReview.firstIndex(where: { $0.id == item.id }) else { return }
        pendingSplitRefundReview.remove(at: index)
        // The answer shows in Decided Refunds at once (top of the
        // list), and the refresh that follows replaces it with the
        // server row.
        let decided = item.decided(with: destination)
        decidedSplitRefundReview.insert(decided, at: 0)
        if let refund = splitRefundReviewTransactions[item.refundTransactionId] {
            decidedSplitRefundReviewTransactions[item.refundTransactionId] = refund
        }
        if let purchase = splitRefundReviewTransactions[item.splitTransactionId] {
            decidedSplitRefundReviewTransactions[item.splitTransactionId] = purchase
        }
        succeed("Refund counts against \(destination.label).")
        Task {
            do {
                try await context.client.rpcs.decideSplitRefundReview(
                    pReviewItemId: item.id,
                    pDestination: destination
                )
                onWeekMathChanged?()
                await refreshReview(force: true)
            } catch {
                // Owner, Nov 30, 2026: a failed action answers with
                // a RED toast, never a green success toast and never
                // silence. The card comes back at its old spot, and
                // the optimistic Decided row is withdrawn.
                decidedSplitRefundReview.removeAll(where: { $0.id == item.id })
                decidedSplitRefundReviewTransactions.removeValue(forKey: item.refundTransactionId)
                decidedSplitRefundReviewTransactions.removeValue(forKey: item.splitTransactionId)
                pendingSplitRefundReview.insert(item, at: min(index, pendingSplitRefundReview.count))
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    private func loadRefundSuggestions(sharedAliases: [MerchantAlias]?) async {
        do {
            // Dec 9, 2026 — refund choose-category: a decided
            // refund leaves the Pending tab — its destination is
            // final and it lives in the Decided tab now. The
            // decisions load in the pending core runs before this
            // in both call paths (loadReview, refreshReview).
            let decidedRefundIds = Set(decidedRefundDestinations.map { $0.refundId })
            let refunds = allTransactions.filter {
                $0.kind == .refund && $0.originalPurchaseId == nil && !$0.excluded
                    && $0.state != .excluded && $0.state != .reversed
                    && !decidedRefundIds.contains($0.id)
            }
            hasUnlinkedRefunds = !refunds.isEmpty
            let purchases = allTransactions.filter {
                ($0.kind == .charge || $0.kind == .fundCharge || $0.kind == .charity || $0.kind == .expense) && !$0.excluded
                    && $0.state != .excluded && $0.state != .reversed
            }
            // Aliases come from the Review load's one shared
            // rules/aliases fetch (Dec 15, 2026 — this load used
            // to fetch them a third time). A failed shared fetch
            // is the suggestions error state, never suggestions
            // computed from stale aliases. Dismissals are the
            // one read left here.
            guard let aliases = sharedAliases else {
                refundSuggestions = []
                linkedRefunds = []
                refundLinksError = "Could not load refund link suggestions. Try again."
                return
            }
            let dismissals = await loadRefundLinkDismissals()
            var linkedTotals: [UUID: Int] = [:]
            for row in allTransactions where row.kind == .refund {
                if let purchaseId = row.originalPurchaseId, !row.excluded,
                   row.state != .excluded, row.state != .reversed {
                    linkedTotals[purchaseId, default: 0] += abs(row.amountCents)
                }
            }
            refundSuggestions = RefundSuggestions.compute(
                refunds: refunds, purchases: purchases,
                aliases: aliases, dismissals: dismissals, linkedTotals: linkedTotals
            )
            refundLinksError = nil
            // Linked refunds (owner, Dec 2, 2026 — Review tabs):
            // the already-linked pairs, from the same load — no
            // extra fetch. A failed suggestions load clears them
            // below, like the suggestions themselves.
            linkedRefunds = LinkedRefunds.compute(transactions: allTransactions)
        } catch {
            refundSuggestions = []
            linkedRefunds = []
            refundLinksError = "Could not load refund link suggestions. Try again."
        }
    }

    /// Refund-link dismissals, fault-tolerant: a failed read is an
    /// empty list (a dismissed pair may be suggested once more),
    /// never a failed suggestions load.
    private func loadRefundLinkDismissals() async -> [RefundLinkDismissal] {
        (try? await context.client.postgrest.refundLinkDismissals(householdId: context.householdId)) ?? []
    }

    /// The allowance bundle, whole or in parts (owner, Dec 15,
    /// 2026 — targeted refresh): `scope` names which of the
    /// five reads run — base, or the settings group (threshold
    /// + set-aside amount/mode + surplus destination). The
    /// full refresh passes `.allowance` and reads all five
    /// together, exactly as before; a base-allowance save
    /// reloads only the base. Unrequested values keep their
    /// last-known state.
    private func loadAllowance(scope: FundsRefreshScope = .allowance) async {
        // Large-purchase threshold (Nov 16, 2026): a separate read,
        // so a missing column (migration not yet applied) fails only
        // this read — nil means the $100 default. It runs alongside
        // the allowance read (Dec 1, 2026 — Funds 15s: the old
        // shape awaited it AFTER the allowance, adding a whole
        // round trip to the Spending card's critical path).
        let allowanceTask = scope.contains(.allowanceBase)
            ? Task { try await context.client.postgrest.householdAllowance(householdId: context.householdId) }
            : nil
        let thresholdTask = scope.contains(.allowanceSettings)
            ? Task { await loadLargePurchaseThreshold() } : nil
        let setAsideTask = scope.contains(.allowanceSettings)
            ? Task { await loadWeeklySetAside() } : nil
        let setAsideModeTask = scope.contains(.allowanceSettings)
            ? Task { await loadWeeklySetAsideMode() } : nil
        let surplusDestinationTask = scope.contains(.allowanceSettings)
            ? Task { await loadSurplusDestination() } : nil
        if let allowanceTask {
            do {
                let allowance = try await allowanceTask.value
                baseAllowanceCents = allowance.baseAllowanceCents
                allowanceExplicitlySet = allowance.allowanceExplicitlySet
                allowanceError = nil
            } catch {
                baseAllowanceCents = nil
                allowanceExplicitlySet = false
                allowanceError = "Could not load your current allowance. Try again."
            }
        }
        if let thresholdTask { largePurchaseThresholdCents = await thresholdTask.value }
        if let setAsideTask { weeklySetAsideCents = await setAsideTask.value }
        if let setAsideModeTask { weeklySetAsideOn = await setAsideModeTask.value }
        if let surplusDestinationTask {
            let surplus = await surplusDestinationTask.value
            surplusDestination = surplus.destination
            surplusDestinationFundId = surplus.fundId
        }
    }

    /// The weekly set-aside, fault-tolerant like the threshold
    /// above: a missing column (migration not yet applied) reads as
    /// nil — never a failed allowance card. The Calculator reads
    /// the same column directly on open; this published copy is
    /// what the allowance-settings field syncs from.
    private func loadWeeklySetAside() async -> Int? {
        try? await context.client.postgrest.householdWeeklySetAsideCents(householdId: context.householdId)
    }

    /// The set-aside on/off mode, fault-tolerant like the amount
    /// above (owner, Dec 3, 2026 — set-aside redesign, Model B):
    /// a missing column (migration not yet applied) or a null
    /// value reads as ON — the server DEFAULTs the mode to 'on',
    /// so the live $75 stays active.
    private func loadWeeklySetAsideMode() async -> Bool {
        let mode = try? await context.client.postgrest.householdWeeklySetAsideMode(householdId: context.householdId)
        return mode != "off"
    }

    /// The surplus destination, fault-tolerant like the set-aside
    /// above (owner, Dec 9, 2026): a missing column (migration
    /// not yet applied) or a null value reads as debt — the server
    /// DEFAULTs the destination to 'debt', so the Debt card never
    /// shows a blank choice.
    private func loadSurplusDestination() async -> (destination: SurplusDestination, fundId: UUID?) {
        guard let row = try? await context.client.postgrest.householdSurplusDestination(householdId: context.householdId) else {
            return (.debt, nil)
        }
        return (SurplusDestination.fromServerValue(row.destination), row.fundId)
    }

    /// Save the surplus destination (owner, Dec 9, 2026): where
    /// the remainder of a week-close surplus goes when it releases.
    /// The close-time surplus-to-debt step is unchanged — this
    /// governs only where the REMAINDER goes. Admin only (the RPC
    /// enforces it); a member's save is refused with a red toast,
    /// never a success toast for a write that did not happen (Dec
    /// 3, 2026 — C-F1, same as saveWeeklySetAside). The choice is
    /// snapshotted when a week closes, so it applies from the next
    /// week that closes. On success the stored copies update at
    /// once and the top toast names the choice; a failure leaves
    /// the old choice showing with a red toast.
    public func setSurplusDestination(_ destination: SurplusDestination, fundId: UUID? = nil) async {
        guard context.isAdmin else {
            toast = Toast(message: "Only an admin can change where the leftover goes.", kind: .error)
            return
        }
        do {
            _ = try await context.client.rpcs.setSurplusDestination(
                pHouseholdId: context.householdId,
                pDestination: destination,
                pFundId: fundId
            )
            surplusDestination = destination
            surplusDestinationFundId = fundId
            succeed("Leftover at week close goes to \(destination.displayName(fundId: fundId, eventFunds: activeEventFunds, fundNames: fundNames)).")
        } catch {
            toast = Toast(message: userMessage(for: error), kind: .error)
        }
    }

    /// The household's large-purchase threshold, fault-tolerant:
    /// a missing column (migration not yet applied) reads as nil,
    /// the $100 default — never a failed allowance card.
    private func loadLargePurchaseThreshold() async -> Int? {
        try? await context.client.postgrest.householdLargePurchaseThreshold(householdId: context.householdId)
    }

    /// Retry just the allowance load (Temporary Allowance error state).
    public func reloadAllowance() async {
        await loadAllowance()
    }

    // MARK: - Carried Debt fund (build 29)

    /// Loads the Debt section. The current week's figures are the
    /// core: D is the balance, P is this week's payment. compute-week
    /// answers on the old server too (without debt_payment_cents);
    /// the rule and payments reads need the new tables, so each
    /// fails independently — a failed rule/payments read hides the
    /// editor and the actions, while the balance still shows.
    /// The debt bundle, whole or in parts (owner, Dec 15,
    /// 2026 — targeted refresh): `scope` names which of the
    /// seven reads run. The full refresh passes `.debt` and
    /// keeps the exact failure semantics below; a targeted
    /// reload (a payment, a rule save) reads only the parts
    /// that action moved and keeps the rest last-known.
    private func loadDebt(scope: FundsRefreshScope = .debt) async {
        // WHY DEBT WAS THE BOTTLENECK (owner, Nov 16, 2026 — build
        // 38): this ran FIVE round-trips one after another
        // (computeWeek → debtSettings → debtPayments → weekCloses →
        // audit log), AND refresh() called it last (#9 of 9) — so
        // Debt was always the last card to leave its skeleton. Now
        // all five start together and the load takes the slowest
        // single call, and refresh() runs it in parallel with the
        // other three cards. The failure semantics are unchanged:
        // a computeWeek failure fails the whole load (balance
        // unknown); each detail read still fails independently.
        let weekTask = scope.contains(.debtWeek)
            ? Task { try await context.client.functions.computeWeek(householdId: context.householdId) }
            : nil
        let ruleTask = scope.contains(.debtRule)
            ? Task { try await context.client.postgrest.debtSettings(householdId: context.householdId) }
            : nil
        let paymentsTask = scope.contains(.debtPayments)
            ? Task { try await context.client.postgrest.debtPayments(householdId: context.householdId) }
            : nil
        let adjustmentsTask = scope.contains(.debtAdjustments)
            ? Task { try await context.client.postgrest.debtAdjustments(householdId: context.householdId) }
            : nil
        let historyTask = scope.contains(.debtHistory)
            ? Task { try await context.client.postgrest.weekCloses(householdId: context.householdId) }
            : nil
        let auditTask = scope.contains(.debtAudit)
            ? Task { try await context.client.postgrest.auditLogPage(householdId: context.householdId, limit: 100) }
            : nil
        let snapshotsTask = scope.contains(.debtSnapshots)
            ? Task { try await context.client.postgrest.setAsideWeekSnapshots(householdId: context.householdId) }
            : nil
        if let weekTask {
            do {
                debtWeek = try await weekTask.value
                debtError = nil
            } catch {
                debtWeek = nil
                debtError = "Could not load debt. Try again."
                // Full load: a computeWeek failure fails the
                // whole bundle, as before. Targeted reload: the
                // detail lists keep their last-known values (or
                // the fresh reads below) — only the balance is
                // unknown, and the error box says so.
                if scope.contains(.debt) {
                    debtRule = nil
                    debtPayments = []
                    debtAdjustments = []
                    debtHistory = []
                    setAsideSnapshots = []
                    debtRuleAudit = []
                    return
                }
            }
        }
        if let ruleTask {
            do { debtRule = try await ruleTask.value ?? .default } catch { debtRule = nil }
        }
        if let paymentsTask {
            do { debtPayments = try await paymentsTask.value } catch { debtPayments = [] }
        }
        if let adjustmentsTask {
            do { debtAdjustments = try await adjustmentsTask.value } catch { debtAdjustments = [] }
        }
        if let historyTask {
            do {
                debtHistory = try await historyTask.value.sorted { $0.weekStart > $1.weekStart }
            } catch { debtHistory = [] }
        }
        if let snapshotsTask {
            do { setAsideSnapshots = try await snapshotsTask.value } catch { setAsideSnapshots = [] }
        }
        if let auditTask {
            do {
                debtRuleAudit = try await auditTask.value.rows.filter { $0.action == "Debt repayment rule changed" }
            } catch { debtRuleAudit = [] }
        }
    }

    // MARK: - Errors / toasts

    public func userMessage(for error: Error) -> String {
        OnBudgetError.displayMessage(for: error)
    }

    private func fail(title: String, error: Error) {
        alertTitle = title
        alertMessage = userMessage(for: error)
    }

    private func succeed(_ message: String) {
        toast = Toast(message: message, kind: .success)
    }

    /// Runs an action with the double-tap guard: the submit button is
    /// disabled before any awaited network call (spec §2.3).
    /// `silent` (owner, Nov 27, 2026 — item 5, optimistic Tzedaka
    /// submit): the caller already showed the success toast and
    /// dismissed, so a failure must NOT raise the alert — it sets an
    /// error toast instead — and a success must NOT fire a second
    /// `succeed()` toast. The double-tap guard still applies.
    /// Build 140: the guard is PER KEY (see busyGuardedKeys) —
    /// a second, different action is no longer silently dropped.
    private func guarded(_ key: String, title: String = "Could Not Complete", silent: Bool = false, work: () async throws -> Void) async {
        guard claimBusyKey(key) else { return }
        defer { releaseBusyKey(key) }
        do {
            try await work()
        } catch {
            if silent {
                toast = Toast(message: userMessage(for: error), kind: .error)
            } else {
                fail(title: title, error: error)
            }
        }
    }

    // MARK: - Add Money (top-up, admin only)

    /// Top-up via `add_fund_money` (Dec 1, 2026 — F-01: the
    /// shortfall-first split is gone; a top-up simply raises the
    /// cap, the whole amount lands in the fund). The server result
    /// is authoritative; the client preview is informational only.
    /// The client key is reused across retries of the same attempt.
    /// Returns true only when the save committed, so the form can
    /// clear and close on success — a failed save must leave the
    /// typed input in place (F-P1-3/F-P1-4).
    /// Total pending top-ups (build 41, Nov 17, 2026): saved but
    /// not yet confirmed in checking. They count for nothing — no
    /// ledger row, no shortfall cover — so the Funds detail shows
    /// this beside Available. Build 43 (owner, Nov 17, 2026 —
    /// "Doesn't show the pending amounts"): Home's expanded
    /// Savings rows now include them too, via
    /// HomeViewModel.pendingTopupsCents.
    public var pendingTopupsCents: Int {
        topups.filter { $0.isPending }.reduce(0) { $0 + $1.amountCents }
    }

    /// The Savings card's Pending figure (build 42, owner Nov 17,
    /// 2026 — the $650 live bug): pending surplus releases + held
    /// weeks (`pendingIncludingHeldCents`) PLUS pending top-ups.
    /// The bug was that the card's Pending row read
    /// `summary.pendingIncludingHeldCents` alone, and pending
    /// top-ups lived only on a separate "Pending Top-Ups" row —
    /// so a $650 pending top-up left Pending at $0.00 and Total at
    /// $0.00. Pending top-ups are real money on its way into the
    /// fund, so they belong in Pending, exactly as the owner reads
    /// the card. The separate row is gone — it would double-present
    /// the same $650.
    public var savingsPendingCents: Int {
        (fundSummary?.pendingIncludingHeldCents ?? 0) + pendingTopupsCents
    }

    public func addTopup(amountCents: Int, note: String, confirmed: Bool) async -> Bool {
        guard claimBusyKey("topup") else { return false }
        defer { releaseBusyKey("topup") }
        if topupClientKey == nil { topupClientKey = UUID().uuidString }
        do {
            let result = try await context.client.rpcs.addFundMoney(
                pHouseholdId: context.householdId,
                pAmountCents: amountCents,
                pNote: note,
                pClientKey: topupClientKey ?? UUID().uuidString,
                pConfirmed: confirmed
            )
            topupClientKey = nil
            if result.status == "pending" {
                succeed("Top-up saved as pending: \(MoneyFormat.formatCents(result.amountCents)).")
            } else {
                succeed("Top-up saved: \(MoneyFormat.formatCents(result.fundAddedCents)) added to fund.")
            }
            // Targeted (Dec 15, 2026): a pending top-up moves
            // no fund money — only the top-up history reloads.
            await refreshTargeted(result.status == "pending" ? [.topups] : [.fund, .topups])
            return true
        } catch {
            fail(title: "Could Not Save Top-Up", error: error)
            return false
        }
    }

    /// Confirm a pending top-up in checking (build 41): the full
    /// amount lands in the fund (F-01 — no shortfall-first split
    /// any more). Admin-only (the history feed is admin-only
    /// already).
    public func confirmTopup(_ row: FundTopup) async -> Bool {
        guard let id = row.id, claimBusyKey("confirm-topup") else { return false }
        defer { releaseBusyKey("confirm-topup") }
        do {
            let result = try await context.client.rpcs.confirmFundTopup(pTopupId: id)
            succeed("Top-up confirmed: \(MoneyFormat.formatCents(result.fundAddedCents)) added to fund.")
            await refreshTargeted([.fund, .topups])
            return true
        } catch {
            fail(title: "Could Not Confirm Top-Up", error: error)
            return false
        }
    }

    /// Reverse a top-up (owner, Dec 2, 2026 — "Should also be able
    /// to delete/reverse these.."): admin only; the row flips to
    /// 'reversed' (append-only — the row stays as history, never
    /// hard-deleted). A pending top-up never moved money, so the
    /// flip is the whole reversal. A confirmed top-up takes its
    /// money back out of the fund — the RPC refuses when the
    /// balance would go negative, and the Remaining guard here
    /// refuses first when the money is already spent (same rule
    /// as Take Money Out: spent money cannot be taken out).
    /// Returns true only when the whole reversal landed.
    public func reverseTopup(_ row: FundTopup) async -> Bool {
        guard let id = row.id, claimBusyKey("reverse-topup") else { return false }
        defer { releaseBusyKey("reverse-topup") }
        guard context.isAdmin else {
            alertTitle = "Admin Only"
            alertMessage = "Only the admin can reverse a top-up."
            return false
        }
        if !row.isPending, !row.isReversed {
            guard fundSummary != nil else {
                alertTitle = "Could Not Reverse Top-Up"
                alertMessage = "Could not load the \(fundName) balance. Try again."
                return false
            }
            let remaining = savingsRemainingCents
            guard row.fundAddedCents <= remaining else {
                alertTitle = "Could Not Reverse Top-Up"
                if remaining <= 0 {
                    alertMessage = "Nothing is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap."
                } else {
                    alertMessage = "Only \(MoneyFormat.formatCents(remaining)) is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap."
                }
                return false
            }
        }
        do {
            let result = try await context.client.rpcs.reverseFundTopup(pTopupId: id)
            if result.replayed {
                succeed("Top-up was already reversed.")
            } else if row.isPending {
                succeed("Top-up reversed — it was pending, so no money moved.")
            } else {
                succeed("Top-up reversed: \(MoneyFormat.formatCents(result.fundAddedCents)) taken out of the fund.")
            }
            await refreshTargeted([.fund, .topups])
            return true
        } catch let error as OnBudgetError {
            // The RPC's own Available guard can still fire (a
            // concurrent spend between the check and the call):
            // surface it as a plain refusal, never an override.
            if case .insufficientFund = error {
                alertTitle = "Could Not Reverse Top-Up"
                alertMessage = "Only \(MoneyFormat.formatCents(savingsRemainingCents)) is left in \(fundName)."
                await refreshTargeted([.fund, .topups])
                return false
            }
            fail(title: "Could Not Reverse Top-Up", error: error)
            return false
        } catch {
            fail(title: "Could Not Reverse Top-Up", error: error)
            return false
        }
    }

    // MARK: - Remove from Savings (owner, Dec 1, 2026 — Savings is a spending fund)
    //
    // Take Money Out is a CAP reduction, not a waterfall: the
    // amount leaves the fund (a negative ledger entry lowers the
    // cap / Available) and goes somewhere the owner chooses
    // (owner, Dec 6, 2026 — "Make it go back to the spending or
    // to pay off debt.. both options would be nice.."). It refuses
    // when the amount exceeds the REMAINING cap (Cap − Spent) —
    // tagging beyond the cap is allowed, so Remaining can be below
    // Available, and money that is already spent cannot be taken
    // out. There is no Pending step and no debt step any more (the
    // old Available → Pending → Carried Debt waterfall is gone
    // with the shortfall-first split, F-01). Neither RPC takes an
    // override — Take Money Out never overrides — and the
    // Remaining guard here is stricter than the RPCs' whenever
    // Spent > 0. "Designate as Savings" and the member fund-request
    // path are gone with it: money enters the fund through top-ups
    // and surplus releases only, and a purchase leaves weekly
    // spending by tagging it to Savings in the Actions sheet's
    // Spending Fund picker.

    /// "Remove from Savings" (Take Money Out): the Savings card's
    /// single remove button. Admin only; refuses when the amount
    /// exceeds the remaining cap. Returns true only when the whole
    /// amount was removed, so the caller clears the typed input
    /// on success only (F-P1-4).
    ///
    /// Destination (owner, Dec 6, 2026): `.spending` returns the
    /// money to this week's Spending via `returnFundToSpending`
    /// (a permanent `fund_returns` row, so compute-week adds it
    /// back to Available); `.debt` pays the carried debt down via
    /// the existing `payDebtFromFund` (a `debt_payments` row with
    /// source 'extra_fund'). Neither path is the old one-way
    /// `allocateFund` call — that lost the money (it left the fund
    /// and arrived nowhere). The debt destination additionally
    /// refuses when there is no debt, or when the amount exceeds
    /// the remaining debt (never silently partial).
    public func removeFromSavings(amountCents: Int, note: String, destination: FundReturnDestination = .spending) async -> Bool {
        guard context.isAdmin else {
            alertTitle = "Admin Only"
            alertMessage = "Only the admin can remove money from \(fundName)."
            return false
        }
        guard amountCents > 0 else {
            alertTitle = "Could Not Remove From \(fundName)"
            alertMessage = "Enter an amount above $0.00."
            return false
        }
        guard busyAction == nil else { return false }
        busyAction = "remove-from-savings"
        defer { busyAction = nil }
        // Unknown balances must not move money by default: the
        // fund summary (the ledger) has to have loaded. The
        // Savings event_funds row is NOT required — the ledger
        // is the book (Cap = fundSummary.availableCents) and
        // spent defaults to $0 without the row (Dec 6, 2026:
        // the live household has no kind='savings' row, so
        // requiring it made Remove fail even though the
        // balance was loaded).
        guard fundSummary != nil else {
            alertTitle = "Could Not Remove From \(fundName)"
            alertMessage = "Could not load the \(fundName) balance. Try again."
            return false
        }
        let remaining = savingsRemainingCents
        guard amountCents <= remaining else {
            alertTitle = "Could Not Remove From \(fundName)"
            if remaining <= 0 {
                alertMessage = "Nothing is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap."
            } else {
                alertMessage = "Only \(MoneyFormat.formatCents(remaining)) is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap."
            }
            return false
        }
        // Debt destination: the amount must also fit the remaining
        // debt — the RPC refuses past it, but the plain in-sheet
        // error here names the debt figure before anything moves.
        // (When the debt has not loaded yet the RPC is the guard:
        // it refuses with no debt to pay, surfaced below.)
        if destination == .debt, let debt = debtBalanceCents {
            guard debt > 0 else {
                alertTitle = "Could Not Remove From \(fundName)"
                alertMessage = "There is no \(debtName) to pay."
                return false
            }
            guard amountCents <= debt else {
                alertTitle = "Could Not Remove From \(fundName)"
                alertMessage = "Only \(MoneyFormat.formatCents(debt)) of \(debtName) is left — the payment cannot be larger than the debt."
                return false
            }
        }
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let ledgerNote = cleanNote.isEmpty ? "Removed from \(fundName)" : "Removed from \(fundName) — \(cleanNote)"
        do {
            // No override is ever passed — the Remaining guard
            // above already refused anything past what is left,
            // and the debt guard above refused anything past the
            // debt. The RPCs' own guards can still fire (a
            // concurrent spend between the check and the call):
            // surface them as a plain refusal, never the override
            // path — Take Money Out never overrides.
            switch destination {
            case .spending:
                try await context.client.rpcs.returnFundToSpending(
                    pHouseholdId: context.householdId,
                    pAmountCents: amountCents,
                    pNote: ledgerNote
                )
            case .debt:
                _ = try await context.client.rpcs.payDebtFromFund(
                    pHouseholdId: context.householdId,
                    pAmountCents: amountCents,
                    pNote: ledgerNote,
                    pOverrideReason: nil
                )
            }
        } catch let error as OnBudgetError {
            // The RPC's own Available guard can still fire (a
            // concurrent spend between the check and the call):
            // surface it as a plain refusal, never the override
            // path — Take Money Out never overrides.
            alertTitle = "Could Not Remove From \(fundName)"
            if case .insufficientFund = error {
                alertMessage = "Only \(MoneyFormat.formatCents(savingsRemainingCents)) is left in \(fundName)."
            } else {
                alertMessage = userMessage(for: error)
            }
            // Targeted (Dec 15, 2026): the refusal names the
            // remaining cap — reload the fund figures behind it.
            await refreshTargeted([.fund])
            return false
        } catch {
            alertTitle = "Could Not Remove From \(fundName)"
            alertMessage = userMessage(for: error)
            await refreshTargeted([.fund])
            return false
        }
        switch destination {
        case .spending:
            succeed("Returned \(MoneyFormat.formatCents(amountCents)) to Spending.")
        case .debt:
            succeed("Paid \(MoneyFormat.formatCents(amountCents)) toward the debt.")
        }
        // Either destination moves the week math (Spending raises
        // this week's Available; Debt lowers the debt and, under
        // rule ALL, this week's payment), so the week recomputes.
        onWeekMathChanged?()
        // Targeted (Dec 15, 2026): fund cap + this week's
        // figures; the debt destination also writes a payment
        // row for the Debt feed.
        await refreshTargeted(destination == .debt ? [.fund, .debtWeek, .debtPayments] : [.fund, .debtWeek])
        return true
    }

    // MARK: - Charity Income & Rate (admin only)

    public func setDefaultRate(basisPoints: Int) async {
        await guarded("rate", title: "Could Not Save Rate") {
            try await context.client.rpcs.setCharityDefaultRate(
                pHouseholdId: context.householdId, pRateBp: basisPoints
            )
            succeed("Default charity rate saved: \(MoneyFormat.formatRateBp(basisPoints))%.")
            await refreshTargeted([.charitySettings])
        }
    }

    /// New income via `record_charity_income`, or a correction via
    /// `correct_charity_income` (append-only reversal + replacement;
    /// the old entry stays, marked reversed). New income also creates
    /// its transactions row (p_create_transaction, Dec 2, 2026), so
    /// it shows in Transactions and Home; a correction updates the
    /// linked row server-side.
    /// Returns true only when the save committed, so the caller
    /// clears the typed input on success only (F-P1-4).
    public func saveIncome(
        correcting income: CharityIncome?,
        amountCents: Int,
        date: String,
        sourceLabel: String,
        rateBp: Int?,
        note: String
    ) async -> Bool {
        var succeeded = false
        await guarded("income", title: "Could Not Save Income") {
            let result: CharityIncomeResult
            if let income {
                result = try await context.client.rpcs.correctCharityIncome(
                    pIncomeId: income.id,
                    pAmountCents: amountCents,
                    pIncomeDate: date,
                    pSourceLabel: sourceLabel,
                    pRateBp: rateBp,
                    pNote: note
                )
                succeed("Income corrected — now commits \(MoneyFormat.formatCents(result.committedCents)).")
            } else {
                result = try await context.client.rpcs.recordCharityIncome(
                    pHouseholdId: context.householdId,
                    pAmountCents: amountCents,
                    pIncomeDate: date,
                    pSourceLabel: sourceLabel,
                    pRateBp: rateBp,
                    pNote: note,
                    pCreateTransaction: true
                )
                succeed("Income saved — commits \(MoneyFormat.formatCents(result.committedCents)) to charity.")
            }
            succeeded = true
            // New / corrected income moves charity accrual (and, for
            // a past date, the stored close of that week), so it
            // recomputes.
            onWeekMathChanged?()
            // Targeted (Dec 15, 2026): the income row (and its
            // transaction row) plus the charity inputs it moved.
            await refreshTargeted([.transactions, .charityIncome])
        }
        return succeeded
    }

    /// Manual top-up to the charity Available balance (owner,
    /// Nov 16, 2026 — build 39): the owner decides to give an
    /// amount (e.g. $25) and adds it by hand. It reuses
    /// `record_charity_income` with a 100% rate override — the
    /// whole amount commits to charity, so Available rises by
    /// exactly the amount. No new server surface and no migration:
    /// the per-income override REPLACES the default (R13), 100% is
    /// inside the legal 0–10000 bp range, and the RPC already
    /// audits the entry (audit_log "Charity income recorded" plus
    /// the income row in the Activity & Transactions feed, source
    /// "Manual add"). It does NOT touch the 10% default rate, the
    /// weekly allowance, or Given/Pending. Returns true only when
    /// the save committed, so the caller clears the typed input on
    /// success only (F-P1-4).
    /// Build 78 (owner, Nov 25, 2026): the note typed in the
    /// Add Money mode of the Tzedaka action sheet is passed
    /// through to the RPC's pNote (was hardcoded "") so it is
    /// actually saved, like the Record path already did.
    public func addToCharity(amountCents: Int, note: String = "", silent: Bool = false) async -> Bool {
        var succeeded = false
        await guarded("add-charity", title: "Could Not Add to \(charityName)", silent: silent) {
            let result = try await context.client.rpcs.recordCharityIncome(
                pHouseholdId: context.householdId,
                pAmountCents: amountCents,
                pIncomeDate: MoneyFormat.todayNY(),
                pSourceLabel: "Manual add",
                pRateBp: 10000,
                pNote: note
            )
            if !silent {
                succeed("Added \(MoneyFormat.formatCents(result.committedCents)) to \(charityName).")
            }
            succeeded = true
            // A manual add commits to charity at once, so it
            // recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.charityIncome])
        }
        return succeeded
    }

    /// Record a cash donation given off-card (build 40, owner Nov 16,
    /// 2026): the owner gave charity in cash and wants to take it
    /// off what he owes. Available decreases by the amount, Given
    /// increases by it, Total (committed) is unchanged — and NO
    /// transaction row is created (that is the whole point: cash is
    /// not traceable as a bank/email transaction). The gift IS
    /// recorded on the charity fund and appears in the Charity
    /// Activity & Transactions feed. The RPC refuses when the amount
    /// exceeds the Available balance, so the gift can never take
    /// Available below $0. Returns true only when the save committed,
    /// so the caller clears the typed input on success only (F-P1-4).
    public func recordCharityCashGift(amountCents: Int, note: String, silent: Bool = false) async -> Bool {
        var succeeded = false
        await guarded("record-cash-gift", title: "Could Not Record Donation", silent: silent) {
            _ = try await context.client.rpcs.recordCharityCashGift(
                pHouseholdId: context.householdId,
                pAmountCents: amountCents,
                pGiftDate: MoneyFormat.todayNY(),
                pNote: note
            )
            await refreshTargeted([.charityCashGifts])
            // Audit (funds, Dec 1, 2026): the toast carries no
            // "left to give" figure — the old code computed it
            // from the refreshed summary but never used it (the
            // RPC's own remainingCents reads high by pending
            // gifts, so it must not be shown either).
            if !silent {
                succeed("Recorded a \(MoneyFormat.formatCents(amountCents)) donation.")
            }
            succeeded = true
            // A cash gift moves Given / Available at once, so it
            // recomputes.
            onWeekMathChanged?()
        }
        return succeeded
    }

    /// Reverse (delete) a cash donation given off-card (build 46, owner
    /// Nov 18, 2026 — "you can't delete it once it was added"):
    /// the gift had NO delete path at all — it lives in
    /// charity_cash_gifts, not the transactions table, so the
    /// Transactions list's Delete never applied to it and the feed
    /// row showed no Delete either. `reverse_charity_cash_gift`
    /// flips the gift to 'reversed' (append-only — the row stays in
    /// the audit trail); the client fetch already filters status =
    /// 'active', so the gift drops out of the feed AND out of Given
    /// (Available rises back) with no other change. NOTE: until
    /// `supabase/reverse-charity-cash-gift.sql` is applied live the
    /// RPC does not exist and this fails with a plain-language
    /// error; nothing is changed.
    public func deleteCharityCashGift(_ gift: CharityCashGift) async -> Bool {
        var succeeded = false
        await guarded("delete-cash-gift", title: "Could Not Delete Donation") {
            let result = try await context.client.rpcs.reverseCharityCashGift(pGiftId: gift.id)
            await refreshTargeted([.charityCashGifts])
            // Same as the record toast above (build 60): the
            // card's Available is committed − given − pending,
            // so the toast uses the refreshed client summary,
            // not the RPC's committed − given figure.
            let leftCents = charitySummary?.remainingCents ?? result.remainingCents
            succeed("Donation removed. \(MoneyFormat.formatCents(leftCents)) left to give.")
            succeeded = true
            // Removing a cash gift moves Given / Available back, so
            // it recomputes.
            onWeekMathChanged?()
        }
        return succeeded
    }

    /// Reverse (delete) a charity income row, with no replacement
    /// (build 46, owner Nov 18, 2026 — "even when you go to correct
    /// it.. you can't delete it"): the Correct flow reverses + REPLACES,
    /// so a mistaken income could never simply be removed. This is
    /// the delete half of that flow — the Correct form offers it
    /// beside Cancel. `reverse_charity_income` flips the
    /// row to 'reversed' (append-only); the committed figure it
    /// carried drops out of Total. NOTE: until
    /// `supabase/reverse-charity-cash-gift.sql` is applied live the
    /// RPC does not exist and this fails with a plain-language
    /// error; nothing is changed.
    public func reverseCharityIncome(_ income: CharityIncome) async -> Bool {
        var succeeded = false
        await guarded("delete-income", title: "Could Not Delete Income") {
            let result = try await context.client.rpcs.reverseCharityIncome(pIncomeId: income.id)
            succeed("Income removed — \(MoneyFormat.formatCents(result.committedCents)) no longer commits to \(charityName).")
            succeeded = true
            // Reversing income drops its charity accrual (and, for a
            // past-dated row, the stored close of that week), so it
            // recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.transactions, .charityIncome])
        }
        return succeeded
    }

    // MARK: - Recurring expenses (build 67, owner Nov 23, 2026)

    /// Save the expense editor's changes (name / amount /
    /// frequency) for one expense. Owner, Dec 1, 2026 — the
    /// editor's Name IS the merchant's name: saving renames the
    /// merchant (display name, everywhere — the bank name never
    /// changes) and the expense takes that name. The display name
    /// is stored UPPER, like every merchant name. The linked
    /// transaction's own amount is never touched. An expense with
    /// no linked transaction (created from scratch) has no
    /// merchant to rename — its name is just the expense's own.
    /// Refreshes, so the list, the Weekly sheet row and the
    /// Calculator all read the new figures at once.
    public func updateExpense(_ expense: RecurringExpense, name: String, amountCents: Int, frequency: ExpenseFrequency) async -> Bool {
        var succeeded = false
        await guarded("update-expense", title: "Could Not Save Expense") {
            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if let transactionId = expense.transactionId {
                let bankName = allTransactions.first(where: { $0.id == transactionId })?.merchant
                try await MerchantRename.applyMerchantDisplayName(
                    client: context.client, householdId: context.householdId, bankName: bankName,
                    transactionId: transactionId, displayName: displayName)
            }
            try await context.client.rpcs.updateRecurringExpense(
                pExpenseId: expense.id, pName: displayName, pAmountCents: amountCents, pFrequency: frequency)
            succeed("Expense saved.")
            succeeded = true
            // Targeted (Dec 15, 2026): the expense list and the
            // merchant rules behind the rename — week figures
            // do not move.
            await refreshTargeted([.expenses, .merchantRules])
        }
        return succeeded
    }

    /// Remove one expense: deletes the expense row AND reclassifies
    /// the linked transaction back to 'charge', so it counts as
    /// weekly spending again. Refreshes, so the list, the Weekly
    /// sheet row, the Calculator and the week figures all read the
    /// new state at once.
    public func removeExpense(_ expense: RecurringExpense) async -> Bool {
        var succeeded = false
        await guarded("remove-expense", title: "Could Not Remove Expense") {
            try await context.client.rpcs.removeRecurringExpense(pExpenseId: expense.id, pReason: "")
            succeed("Expense removed.")
            succeeded = true
            onWeekMathChanged?()
            // Targeted (Dec 15, 2026): the expense list, the
            // reclassified row, this week's figures, and the
            // charity derivation over the fresh history.
            await refreshTargeted([.expenses, .transactions, .debtWeek, .charityReassemble])
        }
        return succeeded
    }

    /// Tag a transaction as a recurring Expense (build 69 — the
    /// Calculator's "Add Recurring Expense" option): the same
    /// tag_transaction_expense RPC the Transactions Actions sheet
    /// uses (admin only, 35-day lock, money-out only), so the new
    /// expense is the SAME row the Recurring Expenses list and the
    /// Calculator read — never a second, disconnected store.
    /// Owner, Dec 1, 2026 (expense-label rule): the editor opens
    /// FIRST with a draft and Save lands here with the name,
    /// amount and frequency the user picked — the frequency is
    /// REQUIRED at label time, no silent monthly default (the old
    /// tagExpense that hardcoded .monthly is gone). The RPC
    /// reclassifies to kind 'expense' and creates the expense row
    /// at the chosen frequency; the editor's name / amount are
    /// then applied the same way updateExpense applies them (the
    /// merchant rename + the expense update). Returns true only
    /// when the tag committed. Build 78 (owner, Nov 25, 2026 —
    /// "tapping an expense goes really slowly"): the refresh runs
    /// in the BACKGROUND — the caller closes the editor at once,
    /// instead of waiting on the full re-fetch.
    /// Build 140 (owner, Dec 2, 2026 — the Xfinity expense never
    /// landed): the save VERIFIES — the row is re-read before the
    /// green toast, so a success toast means the row is really
    /// there. And failures surface as a red toast (silent: true):
    /// the editor is a sheet, and the guarded alert cannot present
    /// over a sheet — the failure used to be invisible.
    public func tagExpense(_ transaction: Transaction, name: String, amountCents: Int, frequency: ExpenseFrequency) async -> Bool {
        var succeeded = false
        await guarded("tag-expense", title: "Could Not Tag as Expense", silent: true) {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can tag transactions as expenses.")
            }
            let expenseId = try await context.client.rpcs.tagTransactionExpense(
                pTransactionId: transaction.id, pFrequency: frequency, pReason: "")
            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            // The editor's name / amount, applied like
            // updateExpense: the name renames the merchant
            // (display name, everywhere), the amount is the
            // recurring amount — the linked transaction's own
            // amount is never touched. Skipped when the editor
            // kept the prefilled values, so the common path is
            // one RPC, not two.
            if MerchantDisplayName.key(displayName) != MerchantDisplayName.key(transaction.merchant) {
                let bankName = allTransactions.first(where: { $0.id == transaction.id })?.merchant
                try await MerchantRename.applyMerchantDisplayName(
                    client: context.client, householdId: context.householdId, bankName: bankName,
                    transactionId: transaction.id, displayName: displayName)
            }
            if MerchantDisplayName.key(displayName) != MerchantDisplayName.key(transaction.merchant)
                || amountCents != transaction.amountCents {
                try await context.client.rpcs.updateRecurringExpense(
                    pExpenseId: expenseId, pName: displayName, pAmountCents: amountCents, pFrequency: frequency)
            }
            // Build 140: verify the row persisted before the
            // green toast — a returned id is not proof on its
            // own (the Xfinity tag returned nothing at all).
            await loadExpenses()
            guard expenses.contains(where: { $0.id == expenseId }) else {
                throw OnBudgetError.unknown("The expense did not save — please try again.")
            }
            succeed("Expense tagged.")
            succeeded = true
            onWeekMathChanged?()
            // Build 78: the refresh runs in the background — the
            // caller closes the editor at once, instead of waiting
            // on the full re-fetch. Targeted (Dec 15, 2026): the
            // expenses already reloaded for the verify above; the
            // reclassified row, this week's figures and the
            // charity derivation reload here, plus the merchant
            // rules when the editor renamed the merchant.
            let renamed = MerchantDisplayName.key(displayName) != MerchantDisplayName.key(transaction.merchant)
            Task {
                await refreshTargeted(renamed
                    ? [.transactions, .debtWeek, .charityReassemble, .merchantRules]
                    : [.transactions, .debtWeek, .charityReassemble])
            }
        }
        return succeeded
    }

    /// Create a recurring expense from scratch (build 78, owner
    /// Nov 25, 2026): no charge to tag — the expense has no
    /// linked transaction (transaction_id NULL). Validated and
    /// admin-checked server-side, like update. Returns the
    /// created expense (built locally, like tagExpense) so the
    /// caller can close the editor at once; the refresh runs in
    /// the background, like tagExpense.
    /// Build 140 (owner, Dec 2, 2026 — the Xfinity expense never
    /// landed): the save VERIFIES — the row is re-read before the
    /// green toast — and failures surface as a red toast
    /// (silent: true), because the guarded alert cannot present
    /// over the editor sheet.
    public func createExpense(name: String, amountCents: Int, frequency: ExpenseFrequency) async -> RecurringExpense? {
        var created: RecurringExpense?
        await guarded("create-expense", title: "Could Not Create Expense", silent: true) {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can create expenses.")
            }
            let expenseId = try await context.client.rpcs.createRecurringExpense(
                pHouseholdId: context.householdId, pName: name, pAmountCents: amountCents, pFrequency: frequency)
            // Build 140: verify the row persisted before the
            // green toast.
            await loadExpenses()
            guard expenses.contains(where: { $0.id == expenseId }) else {
                throw OnBudgetError.unknown("The expense did not save — please try again.")
            }
            created = RecurringExpense(
                id: expenseId, householdId: context.householdId, transactionId: nil,
                name: name, amountCents: amountCents, frequency: frequency)
            succeed("Expense created.")
            // No refresh (Dec 15, 2026): the expenses already
            // reloaded for the verify above, and a from-scratch
            // expense has no linked row — allowance, debt and
            // week figures cannot move.
        }
        return created
    }

    // MARK: - Event spending funds (owner, Nov 28, 2026 — core)

    /// Create an event fund: name + one-time amount + duration.
    /// The amount is a SEPARATE cap the user puts in — NOT taken
    /// from the weekly allowance, and no money moves (budget cap,
    /// not a money pot). Returns the created fund so the caller
    /// can close the form at once; the refresh runs in the
    /// background, like createExpense.
    public func createEventFund(
        name: String, amountCents: Int, durationType: String,
        durationDays: Int? = nil, startsOn: String? = nil, endsOn: String? = nil
    ) async -> EventFund? {
        var created: EventFund?
        await guarded("create-event-fund", title: "Could Not Create Spending Fund") {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can create spending funds.")
            }
            let fundId = try await context.client.rpcs.createEventFund(
                pHouseholdId: context.householdId, pName: name, pAmountCents: amountCents,
                pDurationType: durationType, pDurationDays: durationDays, pStartsOn: startsOn, pEndsOn: endsOn)
            created = EventFund(
                id: fundId, householdId: context.householdId, name: name, amountCents: amountCents,
                durationType: durationType, durationDays: durationDays,
                startsOn: startsOn ?? TransactionFormatting.nyTodayString(), endsOn: endsOn)
            // Owner, Nov 29, 2026 — the created fund appears AT
            // ONCE: the old path waited for the background full
            // refresh (whole-history transactions first) to land,
            // so the fund was invisible for seconds after the
            // success toast — the owner created "Chanuka" and it
            // appeared nowhere. The new fund is newest, so it
            // goes first; the background refresh confirms it.
            if let created {
                eventFunds.insert(created, at: 0)
                // The new fund goes first — and the stored order
                // records it there, so the next fetch keeps it
                // first instead of re-sorting by creation date.
                saveEventFundOrder()
            }
            succeed("Spending fund created.")
            Task { await refreshTargeted([.eventFunds]) }
        }
        return created
    }

    /// Change an event fund's name, amount, or duration — anytime,
    /// while it is active. Any argument left nil keeps its current
    /// value. The refresh runs in the background.
    public func updateEventFund(
        _ fund: EventFund, name: String? = nil, amountCents: Int? = nil, durationType: String? = nil,
        durationDays: Int? = nil, startsOn: String? = nil, endsOn: String? = nil
    ) async -> Bool {
        var succeeded = false
        await guarded("update-event-fund", title: "Could Not Save Spending Fund") {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can change spending funds.")
            }
            try await context.client.rpcs.updateEventFund(
                pFundId: fund.id, pName: name, pAmountCents: amountCents, pDurationType: durationType,
                pDurationDays: durationDays, pStartsOn: startsOn, pEndsOn: endsOn)
            succeed("Spending fund saved.")
            succeeded = true
            Task { await refreshTargeted([.eventFunds]) }
        }
        return succeeded
    }

    /// End an event fund: a status change, not a delete — the
    /// unspent cap disappears with the card and already-tagged
    /// purchases stay as they were. The refresh runs in the
    /// background.
    public func endEventFund(_ fund: EventFund) async -> Bool {
        var succeeded = false
        await guarded("end-event-fund", title: "Could Not End Spending Fund") {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can end spending funds.")
            }
            try await context.client.rpcs.endEventFund(pFundId: fund.id)
            eventFunds.removeAll { $0.id == fund.id }
            succeed("Spending fund ended.")
            succeeded = true
            Task { await refreshTargeted([.eventFunds]) }
        }
        return succeeded
    }

    /// Delete an event fund: the server untags its transactions
    /// back to regular spending first, then deletes the fund.
    /// The refresh runs in the background.
    ///
    /// Surplus destination (owner, Dec 9, 2026): deleting the fund
    /// the leftover goes to is BLOCKED server-side (23514,
    /// `households_surplus_destination_fund_check`) until the
    /// setting moves away — so when this fund IS the current
    /// surplus destination, the setting switches back to debt (the
    /// default) first, as part of the delete. The delete confirm
    /// dialog says so, so the switch is the user's choice, not a
    /// silent move. The backstop below covers a stale local copy
    /// (the setting moved on another device): a blocked delete
    /// still reads as plain words, never raw Postgres text.
    public func deleteEventFund(_ fund: EventFund) async -> Bool {
        var succeeded = false
        await guarded("delete-event-fund", title: "Could Not Delete Spending Fund") {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can delete spending funds.")
            }
            if surplusDestination == .eventFund && surplusDestinationFundId == fund.id {
                _ = try await context.client.rpcs.setSurplusDestination(
                    pHouseholdId: context.householdId,
                    pDestination: .debt
                )
                surplusDestination = .debt
                surplusDestinationFundId = nil
            }
            do {
                try await context.client.rpcs.deleteEventFund(pFundId: fund.id)
            } catch {
                if let plain = Self.surplusDestinationDeleteBlockedMessage(for: error) {
                    throw OnBudgetError.validationFailed(plain)
                }
                throw error
            }
            // Card leaves at once; the targeted reload confirms.
            eventFunds.removeAll { $0.id == fund.id }
            succeed("Spending fund deleted — its purchases count as regular spending again.")
            succeeded = true
            onWeekMathChanged?()
            // Targeted (Dec 15, 2026): the fund list, the
            // untagged rows back in regular spending, and this
            // week's figures.
            Task { await refreshTargeted([.eventFunds, .transactions, .debtWeek, .charityReassemble]) }
        }
        return succeeded
    }

    /// Plain-words refusal when a fund delete is blocked because
    /// the fund is the current surplus destination (server 23514,
    /// `households_surplus_destination_fund_check`). Matches on
    /// the raw server text (`userMessage`, not the display-mapped
    /// one — a 5xx mapping would hide the constraint name).
    /// Nil for any other error — those surface as they do today.
    private static func surplusDestinationDeleteBlockedMessage(for error: Error) -> String? {
        let raw = (error as? OnBudgetError)?.userMessage ?? error.localizedDescription
        guard raw.lowercased().contains("surplus_destination") else { return nil }
        return "Change the “Leftover at week close” setting first — this fund is where your leftover goes right now."
    }

    // MARK: - Calculator income (shared household store, build 69)

    /// The per-device UserDefaults key the Calculator used to
    /// store its income before build 69 (same format as the
    /// Calculator's own `key()` — `hb-budget-calc-<household>-income`).
    private var localCalculatorIncomeKey: String {
        "hb-budget-calc-\(context.householdId)-income"
    }
    /// One-time migration flag (per device): set once the local
    /// income has been uploaded to the shared store.
    private var calculatorIncomeMigratedKey: String {
        "hb-budget-calc-\(context.householdId)-income-migrated"
    }

    /// Load the household's Calculator income from the shared
    /// `calculator_income` table, oldest first, and run the
    /// one-time migration of any per-device income (see
    /// `migrateLocalCalculatorIncome`). Fault-tolerant: a failed
    /// read is an empty list, never a failed page — the Calculator
    /// shows "Nothing added yet" and the user can retry by
    /// reopening it. Called by `refresh()` and by
    /// `ensureCalculatorIncomeLoaded()` when the Calculator opens.
    public func loadCalculatorIncome() async {
        do {
            var rows = try await context.client.postgrest.calculatorIncome(householdId: context.householdId)
            // One-time migration: any per-device income this device
            // still holds is uploaded first (skipping rows already
            // present, so two devices migrating the same entries do
            // not duplicate them), then the local key is cleared.
            // A failed migration leaves the flag unset and the local
            // key intact — it retries on the next load, and nothing
            // is lost. The migration never fails this load: the
            // Calculator reads the shared rows either way.
            await migrateLocalCalculatorIncome(shared: &rows)
            calculatorIncome = rows.map { CalculatorItem(
                id: $0.id, name: $0.name, amountCents: $0.amountCents,
                frequency: CalculatorFrequency(rawValue: $0.frequency) ?? .monthly) }
            calculatorIncomeLoadedAt = Date()
        } catch {
            calculatorIncome = []
        }
    }

    /// Refetch the shared income only when it has never loaded or
    /// is stale (older than 60s) — the Calculator calls this on
    /// open, so a member always sees another member's latest
    /// entries without a fetch on every sheet open.
    public func ensureCalculatorIncomeLoaded() async {
        if let loadedAt = calculatorIncomeLoadedAt, Date().timeIntervalSince(loadedAt) < 60 { return }
        await loadCalculatorIncome()
    }

    /// Save the Calculator's weekly set-aside to the server
    /// (owner, Dec 1, 2026 — §3.9): unlike the other Calculator
    /// inputs, which stay per device, the set-aside MUST reach the
    /// household — week-close reads it there and credits it when
    /// the new week opens. Admin only (the RPC enforces it); a
    /// member's Apply is refused (returns false, never a success
    /// toast for a write that did not happen — Dec 3, 2026,
    /// C-F1). Silent on success — this fires on Apply only; a
    /// failure returns false and shows a red toast, and the
    /// caller's next save retries.
    /// Save the weekly set-aside amount for Extra Spending (owner,
    /// Dec 2, 2026 — spec §3.9; Dec 3, 2026 — set-aside redesign,
    /// Model B: the mode rides the same RPC). `modeOn` is the
    /// DESIRED mode — the RPC's `p_mode` is sent only when it
    /// differs from the stored mode, so an amount-only Apply never
    /// touches the mode and a mode-only toggle never re-sends the
    /// amount's mode. `knownModeOn` is the caller's own synced
    /// mode (the Calculator's server refresh) — when given it is
    /// the comparison baseline instead of the view-model cache,
    /// so a mode flip is never dropped when the two disagree
    /// (Dec 3, 2026 — C-F2: single source of truth per editor).
    /// A member cannot save (returns false — never a success
    /// toast for a write that did not happen; Dec 3, 2026 —
    /// C-F1), and a failure toasts the real error; the caller
    /// checks the returned Bool to decide its own feedback (the
    /// "already the amount" guard lives in the editor, not here).
    /// On success the stored copies update so the editors'
    /// "already" guards read the new truth immediately.
    public func saveWeeklySetAside(_ cents: Int, modeOn: Bool? = nil, knownModeOn: Bool? = nil) async -> Bool {
        guard context.isAdmin else {
            toast = Toast(message: "Only an admin can change the set-aside.", kind: .error)
            return false
        }
        let baselineMode = knownModeOn ?? weeklySetAsideOn
        let modeChanged = modeOn != nil && modeOn != baselineMode
        do {
            try await context.client.rpcs.setWeeklySetAside(pHouseholdId: context.householdId, pCents: cents, pMode: modeChanged ? (modeOn! ? "on" : "off") : nil)
            // One stored value, two editors (owner, Dec 2, 2026 —
            // §3.9): keep the published copies in step, so the
            // allowance-settings field and the Funds detail read
            // the new values at once, without waiting for a refresh.
            weeklySetAsideCents = cents
            if let modeOn { weeklySetAsideOn = modeOn }
            // The set-aside is netted out of this week's Available,
            // so Home's figure moves — it recomputes (debounced,
            // so a burst of keystrokes pays for one run).
            onWeekMathChanged?()
            return true
        } catch {
            toast = Toast(message: userMessage(for: error), kind: .error)
            return false
        }
    }

    /// Make sure the Calculator (and the tag-a-charge picker) has
    /// everything it reads — transactions, recurring expenses and
    /// the shared income — before it reveals. The Funds page's
    /// `refresh()` loads all three, so a Calculator opened from
    /// there returns at once; a Calculator opened from the Weekly
    /// Budget sheet (Home) on a view model whose refresh is still
    /// in flight loads them here instead of flashing "Nothing
    /// added yet" / "No expenses yet" and then filling in. Once
    /// ready it stays ready; later opens only refetch stale
    /// income (see `ensureCalculatorIncomeLoaded`).
    public func ensureCalculatorDataLoaded() async {
        if calculatorDataReady {
            await ensureCalculatorIncomeLoaded()
            return
        }
        async let transactionsLoad: Void = loadTransactions(forceRefresh: false)
        async let expensesLoad: Void = loadExpenses()
        async let incomeLoad: Void = loadCalculatorIncome()
        await transactionsLoad
        await expensesLoad
        await incomeLoad
        calculatorDataReady = true
    }

    /// Add one income source to the shared store (any household
    /// member may add — the Calculator is for all roles). Writes
    /// to Supabase first, then appends the returned row, so the
    /// Calculator and every other device read the same income at
    /// once. Returns the created item, or nil on failure (the
    /// caller shows the error from the guarded toast).
    public func addCalculatorIncome(name: String, amountCents: Int, frequency: CalculatorFrequency) async -> CalculatorItem? {
        var created: CalculatorItem?
        await guarded("add-calculator-income", title: "Could Not Add Income") {
            let row = try await context.client.postgrest.insertCalculatorIncome(
                householdId: context.householdId, name: name, amountCents: amountCents,
                frequency: frequency.rawValue)
            created = CalculatorItem(
                id: row.id, name: row.name, amountCents: row.amountCents,
                frequency: CalculatorFrequency(rawValue: row.frequency) ?? .monthly)
            if let created { calculatorIncome.append(created) }
        }
        return created
    }

    /// Remove one income source from the shared store (any
    /// household member may remove). Deletes from Supabase first,
    /// then drops it from the list, so the Calculator and every
    /// other device read the same income at once. Returns true on
    /// success.
    public func removeCalculatorIncome(_ item: CalculatorItem) async -> Bool {
        var succeeded = false
        await guarded("remove-calculator-income", title: "Could Not Remove Income") {
            try await context.client.postgrest.deleteCalculatorIncome(id: item.id)
            calculatorIncome.removeAll { $0.id == item.id }
            succeeded = true
        }
        return succeeded
    }

    /// One-time migration of the per-device income (build 69):
    /// the Calculator stored its income in UserDefaults until this
    /// build, so a device that entered income before build 69
    /// still holds it locally. On the first load after the build,
    /// each local entry is uploaded to the shared store (skipping
    /// any already present by name + amount + frequency — two
    /// devices migrating the same entries must not duplicate
    /// them), the migration flag is set, and the local key is
    /// cleared. Runs only while the flag is unset and local entries
    /// exist. On failure nothing is cleared and the flag stays
    /// unset, so the next load retries — the local data is never
    /// destroyed by a failed migration. Appends the uploaded rows
    /// to `shared` so the caller reads the merged list at once.
    private func migrateLocalCalculatorIncome(shared: inout [CalculatorIncomeRow]) async {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: calculatorIncomeMigratedKey),
              let data = defaults.data(forKey: localCalculatorIncomeKey),
              let local = try? JSONDecoder().decode([CalculatorItem].self, from: data),
              !local.isEmpty else { return }
        var uploaded: [CalculatorIncomeRow] = []
        for item in local {
            // Skip a row already present (same name + amount +
            // frequency) — another device may have migrated it.
            let alreadyThere = shared.contains {
                $0.name == item.name && $0.amountCents == item.amountCents && $0.frequency == item.frequency.rawValue
            } || uploaded.contains {
                $0.name == item.name && $0.amountCents == item.amountCents && $0.frequency == item.frequency.rawValue
            }
            guard !alreadyThere else { continue }
            do {
                let row = try await context.client.postgrest.insertCalculatorIncome(
                    householdId: context.householdId, name: item.name,
                    amountCents: item.amountCents, frequency: item.frequency.rawValue)
                uploaded.append(row)
            } catch {
                // One failed row stops the migration (the flag stays
                // unset, the local key stays) — the next load
                // retries the remaining rows. The rows already
                // uploaded stay in `shared` below.
                break
            }
        }
        // Only clear the local key once EVERY local entry is
        // accounted for (uploaded, or already present). A partial
        // upload keeps the flag unset so the next load retries the
        // rest — and the uploaded rows are already in `shared`.
        let accounted = local.allSatisfy { item in
            shared.contains { $0.name == item.name && $0.amountCents == item.amountCents && $0.frequency == item.frequency.rawValue }
                || uploaded.contains { $0.name == item.name && $0.amountCents == item.amountCents && $0.frequency == item.frequency.rawValue }
        }
        shared += uploaded
        if accounted {
            defaults.set(true, forKey: calculatorIncomeMigratedKey)
            defaults.removeObject(forKey: localCalculatorIncomeKey)
        }
    }

    /// Delete a transaction row from a Funds feed (build 46, owner
    /// Nov 18, 2026): the charity / Savings Activity feeds showed
    /// transaction rows with NO Actions button, so Delete was only
    /// reachable from the Transactions list — the owner never found
    /// it from the fund where he added the row. Same rules as the
    /// Transactions list's Delete (TransactionsViewModel.delete):
    /// hand-written rows delete permanently; bank/email/file rows
    /// move to Trash (never a true erase — the bank would re-sync
    /// them), with the reason the Trash flow requires. The Funds
    /// view model owns the feedback (its own toast/alert), so the
    /// call goes to the RPCs directly instead of through a
    /// throwaway TransactionsViewModel whose toast would go nowhere.
    public func deleteFundTransaction(_ transaction: Transaction, reason: String, confirmClosedWeek: Bool = false) async -> Bool {
        var succeeded = false
        // Closed-week guard (owner, Dec 3, 2026 — v1): only the
        // exclude path (bank/email/file rows) is guarded — a
        // hand-written row's permanent delete is a different RPC,
        // not in v1.
        if transaction.source != .manual, !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .delete(transaction: transaction, reason: reason))
            return false
        }
        await guarded("delete-fund-tx", title: "Could Not Delete") {
            guard context.isAdmin else {
                throw OnBudgetError.forbidden("Only the admin can delete transactions.")
            }
            let applied = try await runGuardedRPC(transaction, mutation: .delete(transaction: transaction, reason: reason)) {
                if transaction.source == .manual {
                    try await context.client.rpcs.deleteTransaction(pTransactionId: transaction.id)
                    succeed("Transaction deleted.")
                } else {
                    try await context.client.rpcs.excludeTransaction(txnId: transaction.id, reason: reason, pConfirmClosedWeek: confirmClosedWeek)
                    succeed("Moved to trash bin.")
                }
            }
            guard applied else { return }
            succeeded = true
            onWeekMathChanged?()
            // Targeted (Dec 15, 2026): the history, this week's
            // figures, and Given/charity derivation over the
            // fresh history (a deleted gift moves Given).
            await refreshTargeted([.transactions, .debtWeek, .charityGiven, .charityReassemble])
        }
        return succeeded
    }

    /// Remove the weekly allowance override(s) for the current week
    /// onward (up to 4 weeks — the Temporary Allowance range) via
    /// `remove_weekly_allowance_override`, so the base allowance
    /// applies again for those weeks.
    /// NOTE: until `supabase/remove-weekly-allowance-override.sql`
    /// is applied live the RPC does not exist and this fails with a
    /// plain-language error; nothing is changed.
    public func removeTemporaryAllowance(weeks: Int = 4) async {
        await guarded("remove-temp", title: "Could Not Remove Override") {
            try await context.client.rpcs.removeWeeklyAllowanceOverride(
                pHouseholdId: context.householdId,
                firstWeekStart: MoneyFormat.currentSundayNY(),
                weeks: weeks
            )
            succeed("Weekly allowance override removed — the base allowance applies again.")
            // The override set this week's total, so removing it
            // moves Available — it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek])
        }
    }

    // MARK: - Carried Debt fund (admin only, build 29)

    /// Set the base weekly allowance via `set_base_allowance`
    /// (build 30 — the Budget card moved from Settings to the
    /// Spending fund container). Applies from the current week
    /// onward; closed weeks are never rewritten.
    public func setBaseAllowance(cents: Int) async {
        let oldBaseCents = baseAllowanceCents
        await guarded("base-allowance", title: "Could Not Save Allowance") {
            try await context.client.rpcs.setBaseAllowance(pHouseholdId: context.householdId, pCents: cents)
            // Budget-increased notification (Nov 16, 2026): only
            // when the allowance went UP, never on a decrease. The
            // server verifies the stored base matches the new value.
            if let old = oldBaseCents, cents > old {
                await notifyPush([
                    "type": "budget_increased",
                    "household_id": context.householdId.uuidString,
                    "kind": "base",
                    "old_cents": old,
                    "new_cents": cents,
                    "week_start": MoneyFormat.currentSundayNY(),
                ])
            }
            succeed("Allowance saved.")
            // The base sets this week's Available, so it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.allowanceBase, .debtWeek])
        }
    }

    /// Set the large-purchase threshold via
    /// `set_large_purchase_threshold` (Nov 16, 2026 — the Spending
    /// fund setting). Admin only.
    public func setLargePurchaseThreshold(cents: Int) async {
        await guarded("large-purchase-threshold", title: "Could Not Save Threshold") {
            try await context.client.rpcs.setLargePurchaseThreshold(pHouseholdId: context.householdId, pThresholdCents: cents)
            largePurchaseThresholdCents = cents
            succeed("Large purchase threshold saved.")
            // No refresh (Dec 15, 2026): the stored copy above
            // is the figure every reader uses, and nothing else
            // moves — the full reload behind this save was pure
            // wait. (Same local-only pattern as
            // setSurplusDestination.)
        }
    }

    /// Add to Budget (Nov 16, 2026): a one-time top-up to the CURRENT
    /// week's budget only. The caller passes only the amount; the
    /// server adds it to the week's current total and returns the new
    /// total. Fires the budget-increased notification. Returns true
    /// only on success, so the caller clears the typed input on
    /// success only (like addToCharity).
    public func addToBudget(amountCents: Int) async -> Bool {
        var succeeded = false
        await guarded("add-budget", title: "Could Not Top Up Allowance") {
            let newTotalCents = try await context.client.rpcs.addToWeeklyBudget(
                pHouseholdId: context.householdId,
                pWeekStart: MoneyFormat.currentSundayNY(),
                pAmountCents: amountCents
            )
            await notifyPush([
                "type": "budget_increased",
                "household_id": context.householdId.uuidString,
                "kind": "add",
                "old_cents": newTotalCents - amountCents,
                "new_cents": newTotalCents,
                "week_start": MoneyFormat.currentSundayNY(),
            ])
            succeeded = true
            succeed("Added \(MoneyFormat.formatCents(amountCents)).")
            // A top-up raises this week's budget, so it recomputes.
            onWeekMathChanged?()
            // Dec 9, 2026 (Funds six-row alignment): the week's
            // figures (compute-week) carry the top-up inside the
            // override the sheet rows read — so the Added
            // Allowance row updates without a manual refresh.
            // Targeted (Dec 15, 2026): compute-week only.
            await refreshTargeted([.debtWeek])
        }
        return succeeded
    }

    /// Set the repayment rule via `set_debt_repayment_rule`.
    /// Future-only: it applies to the current open week and future
    /// weeks; closed weeks keep their stored payment.
    public func setDebtRule(_ rule: DebtRule) async {
        await guarded("debt-rule", title: "Could Not Save Rule") {
            try await context.client.rpcs.setDebtRepaymentRule(pHouseholdId: context.householdId, rule: rule)
            succeed("\(debtName) repayment rule saved.")
            // The rule sets this week's debt payment, so Home's
            // Available moves — it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek, .debtRule, .debtAudit])
        }
    }

    /// Pay debt from the Extra Fund via `pay_debt_from_fund`.
    /// Returns the remaining debt in cents. Owner, Dec 1, 2026
    /// (Savings is a spending fund): paying from Savings is a cap
    /// reduction — it refuses when the amount exceeds the REMAINING
    /// cap (Cap − Spent), with a plain validation error the form
    /// shows as an alert (no override offer: the override path
    /// would let a payment exceed the remaining cap). Refused when
    /// the amount exceeds the remaining debt (never silently
    /// partial). The RPC's own Available guard can still throw
    /// `.insufficientFund` on a concurrent spend; the form treats
    /// every failure as a plain alert.
    public func payDebtFromFund(amountCents: Int, note: String, overrideReason: String?) async throws -> Int {
        let remainingCap = savingsRemainingCents
        guard amountCents <= remainingCap else {
            if remainingCap <= 0 {
                throw OnBudgetError.validationFailed("Nothing is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap.")
            }
            throw OnBudgetError.validationFailed("Only \(MoneyFormat.formatCents(remainingCap)) is left in \(fundName) — \(MoneyFormat.formatCents(savingsSpentCents)) is already spent against the cap.")
        }
        let remaining = try await context.client.rpcs.payDebtFromFund(
            pHouseholdId: context.householdId,
            pAmountCents: amountCents,
            pNote: note,
            pOverrideReason: overrideReason
        )
        succeed("\(debtName) payment recorded — \(MoneyFormat.formatCents(remaining)) left.")
        // A debt payment moves the stored closes (the walk nets
        // payments against the debt chain), so it recomputes.
        onWeekMathChanged?()
        await refreshTargeted([.fund, .debtWeek, .debtPayments])
        return remaining
    }

    /// Pay the carried debt down from THIS WEEK'S allowance (owner,
    /// Dec 2, 2026 — allowance as a funding source). Parallel to
    /// `payDebtFromFund`, but the money leaves the week's allowance
    /// instead of the fund: the client guards are the remaining
    /// debt and this week's Available (the fresh compute-week
    /// figure — the RPC refuses above either, and above the
    /// server's capacity ceiling). The week math self-corrects
    /// after the payment: refresh() re-fetches compute-week, whose
    /// Available is already net of this week's allowance outflows.
    public func payDebtFromAllowance(amountCents: Int, note: String) async throws -> Int {
        guard let debt = debtBalanceCents, debt > 0 else {
            throw OnBudgetError.validationFailed("There is no \(debtName) to pay.")
        }
        guard amountCents <= debt else {
            throw OnBudgetError.validationFailed("Only \(MoneyFormat.formatCents(debt)) of \(debtName) is left — the payment cannot be larger than the debt.")
        }
        guard let available = debtWeek?.availableCents else {
            throw OnBudgetError.validationFailed("This week's allowance has not loaded yet — try again in a moment.")
        }
        guard amountCents <= available else {
            throw OnBudgetError.validationFailed("Only \(MoneyFormat.formatCents(available)) is left in this week's allowance.")
        }
        let remaining = try await context.client.rpcs.payDebtFromAllowance(
            pHouseholdId: context.householdId,
            pAmountCents: amountCents,
            pNote: note,
            pAvailableCents: available
        )
        succeed("\(debtName) payment recorded — \(MoneyFormat.formatCents(remaining)) left.")
        // A debt payment moves the stored closes (the walk nets
        // payments against the debt chain), so it recomputes.
        onWeekMathChanged?()
        await refreshTargeted([.debtWeek, .debtPayments])
        return remaining
    }

    /// A one-time transfer from this week's allowance to the Extra
    /// Spending fund (owner, Dec 2, 2026 — allowance as a funding
    /// source). Unlike the weekly set-aside (which lands at the
    /// week close), this credits the fund IMMEDIATELY — the
    /// `fund_ledger` row IS the credit — and drops this week's
    /// Available immediately. The client guard is this week's
    /// Available (the fresh compute-week figure — the RPC refuses
    /// above it, and above the server's capacity ceiling).
    /// Returns the remaining Available for this week, in cents.
    public func addToFundFromAllowance(amountCents: Int, note: String) async throws -> Int {
        guard let available = debtWeek?.availableCents else {
            throw OnBudgetError.validationFailed("This week's allowance has not loaded yet — try again in a moment.")
        }
        guard amountCents <= available else {
            throw OnBudgetError.validationFailed("Only \(MoneyFormat.formatCents(available)) is left in this week's allowance.")
        }
        let remainingAvailable = try await context.client.rpcs.transferAllowanceToFund(
            pHouseholdId: context.householdId,
            pAmountCents: amountCents,
            pNote: note,
            pAvailableCents: available
        )
        succeed("\(MoneyFormat.formatCents(amountCents)) added to \(fundName) — \(MoneyFormat.formatCents(remainingAvailable)) left this week.")
        // Moving allowance out of the week changes what the week
        // close counts as unspent, so it recomputes.
        onWeekMathChanged?()
        await refreshTargeted([.fund, .debtWeek])
        return remainingAvailable
    }

    /// Clear (erase) the debt balance via `clear_debt`. No money
    /// moves; the RPC audits it. Refused when there is no debt.
    /// Clear carried debt (admin only). `amountCents == nil` clears
    /// ALL of it (build 29 behaviour); a value clears exactly that
    /// much — a partial write-off, audited the same way, NOT a
    /// payment from the Extra Fund (build 30). Returns true only
    /// when the clear committed, so the form can close on success.
    public func clearDebt(amountCents: Int? = nil, note: String = "") async -> Bool {
        guard busyAction == nil else { return false }
        busyAction = "debt-clear"
        defer { busyAction = nil }
        let before = debtBalanceCents ?? 0
        do {
            let cleared = try await context.client.rpcs.clearDebt(
                pHouseholdId: context.householdId, pNote: note, pAmountCents: amountCents
            )
            let remaining = max(0, before - cleared)
            if cleared >= before {
                succeed("\(debtName) cleared — \(MoneyFormat.formatCents(cleared)) erased.")
            } else {
                succeed("Cleared \(MoneyFormat.formatCents(cleared)) — \(MoneyFormat.formatCents(remaining)) of carried debt left.")
            }
            // Clearing debt moves the stored closes, so it
            // recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek, .debtAdjustments, .debtAudit])
            return true
        } catch {
            fail(title: "Could Not Clear \(debtName)", error: error)
            return false
        }
    }

    /// Add to the carried debt via `add_debt` (build 41 — owner Nov
    /// 17, 2026). Admin only; the RPC records the adjustment and
    /// audits it, and returns the new balance. Returns true only
    /// when the add committed.
    public func addDebt(amountCents: Int, note: String) async -> Bool {
        guard busyAction == nil else { return false }
        busyAction = "debt-add"
        defer { busyAction = nil }
        do {
            let balance = try await context.client.rpcs.addDebt(
                pHouseholdId: context.householdId, pAmountCents: amountCents, pNote: note
            )
            succeed("\(debtName) increased by \(MoneyFormat.formatCents(amountCents)) — now \(MoneyFormat.formatCents(balance)).")
            // A manual debt adjustment moves the stored closes
            // (the walk nets adjustments into the debt chain), so
            // it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek, .debtAdjustments, .debtAudit])
            return true
        } catch {
            fail(title: "Could Not Add \(debtName)", error: error)
            return false
        }
    }

    /// Set the carried debt to a total via `set_debt` (build 41).
    /// Admin only; the adjustment is the delta against the current
    /// balance, recorded and audited by the RPC, which returns the
    /// new balance. The caller pre-validates that the target differs
    /// from the current balance (the RPC raises on a zero delta).
    public func setDebt(amountCents: Int, note: String) async -> Bool {
        guard busyAction == nil else { return false }
        busyAction = "debt-set"
        defer { busyAction = nil }
        do {
            let balance = try await context.client.rpcs.setDebt(
                pHouseholdId: context.householdId, pAmountCents: amountCents, pNote: note
            )
            succeed("\(debtName) set to \(MoneyFormat.formatCents(balance)).")
            // A manual debt adjustment moves the stored closes
            // (the walk nets adjustments into the debt chain), so
            // it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek, .debtAdjustments, .debtAudit])
            return true
        } catch {
            fail(title: "Could Not Set \(debtName)", error: error)
            return false
        }
    }

    /// Rename a fund (build 37 — fund rename, owner Nov 16, 2026).
    /// Admin only, server-side. The name is stored exactly as typed
    /// (no Title Case forcing); an empty name resets that fund to
    /// its default. Returns the household's updated fund_names map
    /// on success, so the caller (FundsView) can update the shared
    /// `appState.fundNames` — the ONE source every view reads from.
    /// On failure the plain-language error is set on `alertTitle` /
    /// `alertMessage` and nil is returned.
    public func renameFund(section: FundSectionID, name: String) async -> [String: String]? {
        guard busyAction == nil else { return nil }
        busyAction = "fund-rename"
        defer { busyAction = nil }
        do {
            let names = try await context.client.rpcs.setFundName(
                pHouseholdId: context.householdId, pFundKey: section.rawValue, pName: name
            )
            let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if shown.isEmpty {
                succeed("\(section.displayName) reset to its default name.")
            } else {
                succeed("Fund renamed to \"\(shown)\".")
            }
            return names
        } catch {
            fail(title: "Could Not Rename Fund", error: error)
            return nil
        }
    }

    /// Set a fund's custom icon (build 41 — customizable fund
    /// icons, owner Nov 16, 2026). Mirrors renameFund exactly:
    /// admin only, server-side; an empty icon resets that fund to
    /// its default icon. Returns the household's updated fund_icons
    /// map on success, so the caller (FundsView) can update the
    /// shared `appState.fundIcons` — the ONE source every view
    /// reads from. On failure the plain-language error is set on
    /// `alertTitle` / `alertMessage` and nil is returned.
    public func setFundIcon(section: FundSectionID, icon: String) async -> [String: String]? {
        guard busyAction == nil else { return nil }
        busyAction = "fund-icon"
        defer { busyAction = nil }
        do {
            let icons = try await context.client.rpcs.setFundIcon(
                pHouseholdId: context.householdId, pFundKey: section.rawValue, pIcon: icon
            )
            let shown = icon.trimmingCharacters(in: .whitespacesAndNewlines)
            if shown.isEmpty {
                succeed("\(section.displayName) reset to its default icon.")
            } else {
                succeed("Fund icon changed.")
            }
            return icons
        } catch {
            fail(title: "Could Not Change Fund Icon", error: error)
            return nil
        }
    }

    /// Set a fund's Home prominence (build 46 — the simpler Home,
    /// owner Nov 18, 2026). Mirrors setFundIcon exactly: admin
    /// only, server-side. Returns the household's updated
    /// fund_prominence map on success, so the caller (FundsView)
    /// can update the shared `appState.fundProminence` — the ONE
    /// source Home reads from. On failure the plain-language error
    /// is set on `alertTitle` / `alertMessage` and nil is returned.
    public func setFundProminence(section: FundSectionID, prominence: FundProminence) async -> [String: String]? {
        guard busyAction == nil else { return nil }
        busyAction = "fund-prominence"
        defer { busyAction = nil }
        do {
            let map = try await context.client.rpcs.setFundProminence(
                pHouseholdId: context.householdId, pFundKey: section.rawValue, pProminence: prominence.rawValue
            )
            // No fund name in the toast: the view model holds no
            // custom names, and the sheet it was changed from is
            // titled with the current name already.
            succeed("Now shows on Home as \(prominence.rawValue).")
            return map
        } catch {
            fail(title: "Could Not Change Home Layout", error: error)
            return nil
        }
    }

    /// Hide a fund from Home, or show it again (build 47 —
    /// owner, Nov 19, 2026). Only Savings and Overspent (Past)
    /// may be hidden — Spending and Tzedaka are built in and the
    /// server refuses them. Mirrors setFundProminence: admin
    /// only, server-side. Returns the household's updated
    /// fund_hidden map on success, so the caller (FundsView) can
    /// update the shared `appState.fundHidden` — the ONE source
    /// Home reads from. Hiding never touches the fund's
    /// prominence, so showing it again puts it back where it was.
    public func setFundHidden(section: FundSectionID, hidden: Bool) async -> [String: Bool]? {
        guard claimBusyKey("fund-hidden") else { return nil }
        defer { releaseBusyKey("fund-hidden") }
        do {
            let map = try await context.client.rpcs.setFundHidden(
                pHouseholdId: context.householdId, pFundKey: section.rawValue, pHidden: hidden
            )
            succeed(hidden ? "Hidden from Home." : "Back on Home.")
            return map
        } catch {
            fail(title: "Could Not Change Home Layout", error: error)
            return nil
        }
    }

    /// Hide an EVENT fund from Home, or show it again (build 140 —
    /// owner, Dec 2, 2026: the fixed cards had the toggle, event
    /// funds like Chanuka didn't). Same map and RPC as
    /// `setFundHidden`, keyed "event:<fund-uuid>" (see
    /// FundHomeVisibility.eventKey); default VISIBLE — a missing
    /// key means shown, per the Nov 29 auto-show rule. Needs the
    /// server patch server-patch/set-fund-hidden-event-keys.sql:
    /// until it lands the RPC refuses the key and this fails with
    /// a red toast, never silence.
    public func setEventFundHidden(fund: EventFund, hidden: Bool) async -> [String: Bool]? {
        guard claimBusyKey("fund-hidden") else { return nil }
        defer { releaseBusyKey("fund-hidden") }
        do {
            let map = try await context.client.rpcs.setFundHidden(
                pHouseholdId: context.householdId,
                pFundKey: FundHomeVisibility.eventKey(for: fund.id),
                pHidden: hidden
            )
            succeed(hidden ? "Hidden from Home." : "Back on Home.")
            return map
        } catch {
            fail(title: "Could Not Change Home Layout", error: error)
            return nil
        }
    }

    // MARK: - Review: held refunds

    /// Release a held refund via `resolve_held_refund`
    /// (`p_action='release'`). Web PR #62 fixed the server live
    /// Nov 9, 2026: the releasable state is `status='held'`
    /// (matching the live held_refunds CHECK); the repo copy of the
    /// function in `supabase/merged-audit-held-release-atomic.sql`
    /// is synced to that fix on this branch. The earlier "LIVE
    /// DEFECT" note claiming the server still expects 'pending'
    /// was stale — this branch's SQL copy predated the PR #62 merge,
    /// not a live refusal. A server refusal still surfaces verbatim
    /// in an alert. Live verification in the test household is still
    /// owed (no live check was possible from here).
    public func releaseHeldRefund(_ held: HeldRefund) async {
        await guarded("release-\(held.id.uuidString)", title: "Could Not Release") {
            try await context.client.rpcs.resolveHeldRefund(
                pHeldId: held.id, pAction: .release, pNote: ""
            )
            // Dec 3, 2026 — R-P11: a release moves money, so it
            // answers with a confirmation toast, never silence.
            succeed("Held refund released.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        }
    }

    // MARK: - Review: duplicates

    /// Merge (Same Purchase) or separate via
    /// `resolve_duplicate_candidate`. Merge keeps the canonical row
    /// and excludes the duplicate — it NEVER deletes a row.
    /// Optimistic resolve (owner, Nov 29, 2026 — the Same
    /// Purchase button greyed out and lagged): the old path held
    /// `guarded("dedupe-<id>")` across the RPC await PLUS a full
    /// `refresh()`, and ReviewView greys both buttons while
    /// `busyAction` is set — so the tap sat grey through the
    /// round-trip and the reload. Now the card leaves the pending
    /// list and the success toast shows AT ONCE, the RPC runs in
    /// the background, and the refresh follows it; only a failure
    /// brings the card back (at its old spot) with the error. The
    /// synchronous removal is the double-tap guard — a second tap
    /// finds the candidate already gone. Same path for Same
    /// Purchase (merge) and Separate. Dec 1, 2026 — the
    /// background refresh is the LIGHTWEIGHT
    /// `refreshReview(force: true)`, not the full `refresh()`:
    /// the full reload (~40 requests, compute-week included)
    /// ran behind every resolve and froze the page after the
    /// toast (owner, Separate); the review refresh reloads only
    /// what a resolve can have changed.
    /// Owner, Nov 30, 2026: the "Remember as same merchant"
    /// toggle is gone from the duplicate cards — it was confusing
    /// and did nothing anyone could see — so no alias is ever
    /// taught from Review now: `p_remember_alias` is always
    /// false here. (What it did: on a Same Purchase tap with the
    /// toggle on, the server inserted a row into
    /// `merchant_aliases` pairing the two merchant spellings.
    /// Aliases confirmed in the past stay in the table as evidence
    /// for the refund-link suggestions; nothing deletes them.)
    public func resolveDuplicate(
        _ candidate: DuplicateCandidate,
        action: DuplicateResolutionAction,
        confirmClosedWeek: Bool = false
    ) async {
        guard let index = pendingDuplicates.firstIndex(where: { $0.id == candidate.id }) else { return }
        // Closed-week guard (owner, Dec 3, 2026 — v1): merge only.
        // Separate touches nothing, so it is never guarded (PR #152:
        // `separate` is never guarded server-side either). The pair's
        // earliest closed week is the one named.
        if action == .merge, !confirmClosedWeek,
           let closed = await closedWeek(forTransactionIds: [candidate.canonicalTransactionId, candidate.duplicateTransactionId], householdId: context.householdId, postgrest: context.client.postgrest) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .resolveDuplicate(candidate: candidate, action: action))
            return
        }
        pendingDuplicates.remove(at: index)
        succeed(action == .merge ? "Marked as the same purchase." : "Kept as separate purchases.")
        Task {
            do {
                try await context.client.rpcs.resolveDuplicateCandidate(
                    pCandidateId: candidate.id,
                    pAction: action,
                    pNote: "",
                    pRememberAlias: false,
                    pConfirmClosedWeek: confirmClosedWeek
                )
                // Only a merge changes rows (the duplicate is
                // excluded); Separate keeps both and touches
                // nothing, so it never recomputes.
                if action == .merge { onWeekMathChanged?() }
                await refreshReview(force: true)
            } catch {
                // Audit, Dec 1, 2026: the old path called `fail()`
                // here, which raised an alert — while the green
                // "Marked as the same purchase." / "Kept as separate
                // purchases." toast from `succeed()` above stayed on
                // screen. Success toast + failure alert at once is a
                // contradiction, and it breaks the owner's rule that
                // a failed action answers with a RED toast, never a
                // green success toast. Match the sibling optimistic
                // resolvers (P2P, split refund, merchant pair):
                // the red error toast replaces the green one, the
                // card comes back at its old spot, no alert.
                pendingDuplicates.insert(candidate, at: min(index, pendingDuplicates.count))
                if closedWeekRefusalMessage(error) != nil,
                   let closed = await closedWeek(forTransactionIds: [candidate.canonicalTransactionId, candidate.duplicateTransactionId], householdId: context.householdId, postgrest: context.client.postgrest) {
                    pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .resolveDuplicate(candidate: candidate, action: action))
                } else {
                    toast = Toast(message: userMessage(for: error), kind: .error)
                }
            }
        }
    }

    public func reopenDuplicate(_ candidate: DuplicateCandidate) async {
        await guarded("reopen-\(candidate.id.uuidString)", title: "Could Not Reopen") {
            try await context.client.rpcs.reopenDuplicateCandidate(pCandidateId: candidate.id)
            // Dec 3, 2026 — R-P11: a reopen answers with a
            // confirmation toast, never silence.
            succeed("Duplicate moved back to Pending.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        }
    }

    // MARK: - Review: P2P review queue (owner, Nov 30, 2026 — layer 2)

    /// Answer one flagged payment via `resolve_p2p_review_item`:
    /// the answer becomes a merchant rule (so the merchant is
    /// never asked about again) and stamps the row — except
    /// 'not_p2p', which teaches "never flag this merchant" and
    /// leaves the row unstamped. Optimistic, like resolveDuplicate:
    /// the card leaves the pending list and the success toast
    /// shows AT ONCE, the RPC runs in the background, and the
    /// refresh follows it; only a failure brings the card back (at
    /// its old spot) with the error. The synchronous removal is
    /// the double-tap guard — a second tap finds the item already
    /// gone.
    public func resolveP2PReview(_ item: P2PReviewItem, method: P2PMethodChoice) async {
        guard let index = pendingP2PReview.firstIndex(where: { $0.id == item.id }) else { return }
        pendingP2PReview.remove(at: index)
        // The answer shows in Decided Payments at once (top of the
        // list), and the refresh that follows replaces it with the
        // server row.
        let decided = item.resolved(with: method.ruleValue)
        resolvedP2PReview.insert(decided, at: 0)
        if let transaction = p2pReviewTransactions[item.transactionId] {
            resolvedP2PReviewTransactions[item.transactionId] = transaction
        }
        if method == .notP2P {
            succeed("Marked as not a P2P payment — it won't be flagged again.")
        } else {
            succeed("Marked as \(method.label) — future payments will be tagged automatically.")
        }
        Task {
            do {
                try await context.client.rpcs.resolveP2PReviewItem(
                    pItemId: item.id,
                    pMethod: method.ruleValue
                )
                await refreshReview(force: true)
            } catch {
                // Owner, Nov 30, 2026: a failed action answers with
                // a RED toast, never a green success toast and never
                // silence. The card comes back at its old spot, and
                // the optimistic Decided row is withdrawn.
                resolvedP2PReview.removeAll(where: { $0.id == item.id })
                resolvedP2PReviewTransactions.removeValue(forKey: item.transactionId)
                pendingP2PReview.insert(item, at: min(index, pendingP2PReview.count))
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    /// Change an already-decided payment's method (owner, Nov 30,
    /// 2026 — Decided Payments, Change). Optimistic, like the
    /// resolve above: the row wears the new answer at once, the
    /// rule + the row stamp follow in the background, and the
    /// refresh replaces it with the server row. A failure puts the
    /// old answer back and answers with a RED toast (owner rule:
    /// a failed action never shows a green toast, never silence).
    /// The rule is found first (the resolve taught a rule whose
    /// pattern is the merchant as stored) and edited in place, so
    /// a change never spawns a second rule for the same merchant;
    /// when no rule is found — e.g. it was deleted — the 6-arg
    /// create upserts one, the same as Mark-as. The 6-arg update
    /// clears p_p2p_method when passed null, so the new method is
    /// always passed, never null.
    public func changeP2PDecision(_ item: P2PReviewItem, method: P2PMethodChoice) async {
        guard let index = resolvedP2PReview.firstIndex(where: { $0.id == item.id }) else { return }
        // Audit, Dec 1, 2026: the old path returned silently when
        // the decided payment's transaction row had not loaded
        // (deleted row, or a fetch that returned fewer rows) — the
        // Decided row still offers Change, so a tap did nothing:
        // no toast, no error, no change. A tap that does nothing
        // must answer with a RED toast, never silence.
        guard let transaction = resolvedP2PReviewTransactions[item.transactionId] else {
            toast = Toast(message: "Couldn't load that payment. Try again.", kind: .error)
            return
        }
        let merchantName = TransactionFormatting.displayMerchant(transaction.merchant)
        let updated = item.resolved(with: method.ruleValue)
        resolvedP2PReview[index] = updated
        if method == .notP2P {
            succeed("\(merchantName) won't be flagged again.")
        } else {
            succeed("Future payments from \(merchantName) will be tagged \(method.label).")
        }
        Task {
            do {
                // Dec 3, 2026 — R-P14: look the rule up by its
                // proper key — the squash-normalised pattern /
                // display name, the same normalisation the server
                // keys `pattern_key` on — not a raw lowercased
                // comparison, which misses on spacing, case and
                // punctuation and then creates a duplicate rule
                // via the fallback create below.
                let merchantSquash = MerchantDisplayName.squash(transaction.merchant)
                if let rule = merchantRules.first(where: {
                    MerchantDisplayName.squash($0.patternText) == merchantSquash
                        || MerchantDisplayName.squash($0.displayName) == merchantSquash
                }) {
                    try await context.client.rpcs.updateMerchantRule(
                        pRuleId: rule.id,
                        pDisplayName: rule.displayName,
                        pFixedKind: rule.fixedKind,
                        pMatchType: rule.matchType,
                        pPattern: rule.patternText,
                        pP2PMethod: method.ruleValue
                    )
                } else {
                    _ = try await context.client.rpcs.createMerchantRule(
                        pHouseholdId: context.householdId,
                        pPattern: transaction.merchant,
                        pMatchType: "exact",
                        pDisplayName: transaction.merchant,
                        pFixedKind: nil,
                        pP2PMethod: method.ruleValue
                    )
                }
                try await context.client.rpcs.setTransactionP2PMethod(
                    pTransactionId: transaction.id,
                    pMethod: method.rowValue
                )
                await refreshReview(force: true)
            } catch {
                if let current = resolvedP2PReview.firstIndex(where: { $0.id == item.id }) {
                    resolvedP2PReview[current] = item
                }
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    // MARK: - Review: Possibly Same Merchant

    /// Load the look-alike merchant pairs (owner, Nov 30, 2026):
    /// conservative candidates only — one name contained in the
    /// other, same words with a different ending — from the same
    /// entry build the Merchants page uses, so Review and the page
    /// agree. Pairs already merged (an alias row) or separated
    /// (a separation row) never come back. Charity merchants are
    /// never candidates (the TOIREMORG $2 pair is two real gifts).
    private func loadMerchantPairs(rulesTask: Task<(rules: [MerchantRule], aliases: [MerchantAlias])?, Never>) async {
        guard context.isAdmin else {
            merchantPairCandidates = []
            merchantPairsError = nil
            return
        }
        do {
            // Rules + aliases come from the Review load's one
            // shared fetch (Dec 15, 2026) — this load used to
            // refetch both. The distinct merchant names derive
            // from the shared whole-history cache instead of a
            // `distinctMerchants` scan of the transactions table:
            // the Review load already fetches that history (same
            // Nov 1 floor), so this joins its in-flight fetch or
            // reuses the warm copy and costs no request of its
            // own. Only separations are read here. A failed
            // shared fetch is this section's error state, never
            // candidates computed from partial rules.
            async let separationsLoad = context.client.postgrest.merchantSeparations(householdId: context.householdId)
            async let historyLoad = historyCache.history(
                householdId: context.householdId
            ) { [context] in
                try await context.client.postgrest.allTransactions(householdId: context.householdId)
            }
            guard let shared = await rulesTask.value else {
                merchantPairCandidates = []
                merchantPairsError = "Could not load possible same merchants. Try again."
                return
            }
            let separations = try await separationsLoad
            // Same derivation `distinctMerchants` applied to its
            // merchant-column scan: non-blank names, deduped,
            // sorted — the entries build sees identical input.
            let history = try await historyLoad
            let merchants = Array(Set(history.rows.map(\.merchant)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })).sorted()
            let entries = MerchantEntries.build(merchants: merchants, rules: shared.rules, aliases: shared.aliases)
            merchantPairEntries = entries
            merchantPairCandidates = MerchantEntries.candidates(entries: entries, aliases: shared.aliases, separations: separations)
            merchantPairsError = nil
        } catch {
            merchantPairCandidates = []
            merchantPairsError = "Could not load possible same merchants. Try again."
        }
    }

    /// Conflicting merchant rules (build 140, owner Dec 2, 2026 —
    /// TOIREM / TOIREMORG): detection runs server-side on every
    /// Review load and returns the pending flags. A failure leaves
    /// the previous list and shows the error box — the section
    /// must not read as "no conflicts" when the server half
    /// simply hasn't landed yet (the detect RPC 404s until the
    /// patch is applied).
    private func loadRuleConflicts() async {
        guard context.isAdmin else {
            ruleConflicts = []
            ruleConflictsError = nil
            return
        }
        do {
            ruleConflicts = try await context.client.rpcs.detectMerchantRuleConflicts(
                pHouseholdId: context.householdId)
            ruleConflictsError = nil
        } catch {
            ruleConflicts = []
            ruleConflictsError = "Could not check for conflicting merchant rules. Try again."
        }
    }

    /// Decided merchant-rule conflicts (owner, Dec 2, 2026 —
    /// Review tabs): the Keep Both / Merged pairs for the Decided
    /// tab. A direct table read — the detect RPC only ever
    /// returns the pending flags. A failure leaves the previous
    /// list and shows the error box, like the pending load.
    private func loadResolvedRuleConflicts() async {
        guard context.isAdmin else {
            resolvedRuleConflicts = []
            resolvedRuleConflictsError = nil
            return
        }
        do {
            resolvedRuleConflicts = try await context.client.postgrest.resolvedMerchantRuleConflicts(
                householdId: context.householdId)
            resolvedRuleConflictsError = nil
        } catch {
            resolvedRuleConflicts = []
            resolvedRuleConflictsError = "Could not load decided rule conflicts. Try again."
        }
    }

    /// "Keep Both" (owner, Dec 2, 2026): the human decided the two
    /// rules are both wanted. Optimistic, like the P2P resolve:
    /// the card leaves at once, a failure puts it back and
    /// answers with a RED toast. Never deletes or merges a rule.
    /// On success the review refreshes, like the Merge path — so
    /// the pair shows in the Decided tab at once.
    public func resolveRuleConflict(_ conflict: MerchantRuleConflict) async {
        guard let index = ruleConflicts.firstIndex(where: { $0.id == conflict.id }) else { return }
        ruleConflicts.remove(at: index)
        do {
            try await context.client.rpcs.resolveMerchantRuleConflict(pConflictId: conflict.id)
            succeed("Kept both rules — they won't be flagged again.")
            await refreshReview(force: true)
        } catch {
            ruleConflicts.insert(conflict, at: index)
            // Dec 3, 2026 — R-N4: surface the server's message
            // verbatim, like the sibling resolvers — a generic
            // "try again" hides the reason.
            toast = Toast(message: userMessage(for: error), kind: .error)
        }
    }

    /// "Merge" (owner, Dec 2, 2026): the human picked one rule to
    /// keep — the other rule's pattern becomes an extra spelling
    /// of the kept rule (same mechanism as the Same Merchant
    /// merge: the folded rule is re-pointed at the winner's
    /// display name and fixed kind, so old rows re-apply and new
    /// rows match under the winner; the rule row itself stays,
    /// listed in the winner entry's Included spellings and
    /// removable later). One atomic server call. Optimistic, like
    /// Keep Both: the card leaves at once, a failure puts it back
    /// and answers with a RED toast. A success refreshes Review,
    /// so other pairs the folded rule was in re-flag or clear.
    public func mergeRuleConflict(_ conflict: MerchantRuleConflict, winningRule: MerchantRule) async {
        guard let index = ruleConflicts.firstIndex(where: { $0.id == conflict.id }) else { return }
        ruleConflicts.remove(at: index)
        do {
            try await context.client.rpcs.mergeMerchantRuleConflict(
                pConflictId: conflict.id, pWinnerRuleId: winningRule.id)
            succeed("Merged — \(TransactionFormatting.displayMerchant(winningRule.displayName)) now covers both rules.")
            // The folded rule's rows re-apply under the winner's
            // kind, so it recomputes.
            onWeekMathChanged?()
            await refreshReview(force: true)
        } catch {
            ruleConflicts.insert(conflict, at: index)
            // Dec 3, 2026 — R-N4: surface the server's message
            // verbatim, like the sibling resolvers.
            toast = Toast(message: userMessage(for: error), kind: .error)
        }
    }

    /// Merge one pair into ONE entry (owner, Nov 30, 2026 — Same
    /// Merchant): the merged spelling's rule is re-pointed at the
    /// surviving display name — same pattern, match, kind, and
    /// method; only the name changes — so old + new rows under
    /// either spelling show the one name and follow the one rule,
    /// and the merged-away spelling appears nowhere as its own
    /// entry (it lands in the surviving entry's Included
    /// spellings, removable later). No new server code: the
    /// existing 6-arg create / update re-apply to old rows and
    /// catch new rows at ingestion. The 6-arg update clears
    /// p_p2p_method when passed null, so a rule WITH a method
    /// uses the 6-arg form and a rule without one uses the 5-arg
    /// form (which leaves it untouched). Optimistic, like the P2P
    /// resolve: the card leaves at once, a failure puts it back
    /// and answers with a RED toast.
    public func mergeMerchantPair(_ candidate: MerchantPairCandidate) async {
        guard let mergedEntry = merchantPairEntries.first(where: {
            MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(candidate.mergedName)
        }) else {
            toast = Toast(message: "Couldn't find that merchant. Try again.", kind: .error)
            return
        }
        guard let index = merchantPairCandidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        merchantPairCandidates.remove(at: index)
        let survivorDisplay = candidate.survivingName
        let mergedDisplay = candidate.mergedName
        succeed("Merged — \(TransactionFormatting.displayMerchant(mergedDisplay)) now shows as \(TransactionFormatting.displayMerchant(survivorDisplay)).")
        Task {
            do {
                if let rule = mergedEntry.backingRule {
                    if let method = rule.p2pMethod {
                        try await context.client.rpcs.updateMerchantRule(
                            pRuleId: rule.id,
                            pDisplayName: survivorDisplay,
                            pFixedKind: rule.fixedKind,
                            pMatchType: rule.matchType,
                            pPattern: rule.patternText,
                            pP2PMethod: method
                        )
                    } else {
                        try await context.client.rpcs.updateMerchantRule(
                            pRuleId: rule.id,
                            pDisplayName: survivorDisplay,
                            pFixedKind: rule.fixedKind,
                            pMatchType: rule.matchType,
                            pPattern: rule.patternText
                        )
                    }
                } else {
                    _ = try await context.client.rpcs.createMerchantRule(
                        pHouseholdId: context.householdId,
                        pPattern: mergedEntry.bankName,
                        pMatchType: "exact",
                        pDisplayName: survivorDisplay,
                        pFixedKind: nil
                    )
                }
                await refreshReview(force: true)
            } catch {
                merchantPairCandidates.insert(candidate, at: min(index, merchantPairCandidates.count))
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    /// Separate means different, never asked again (owner, Nov 30,
    /// 2026): the pair is recorded by bank name (the stable
    /// identity — display names can change), and the candidates
    /// reload without it. Optimistic, like the merge: the card
    /// leaves at once, a failure puts it back with a RED toast.
    public func separateMerchantPair(_ candidate: MerchantPairCandidate) async {
        guard let index = merchantPairCandidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        merchantPairCandidates.remove(at: index)
        succeed("Kept separate — these two won't be suggested again.")
        Task {
            do {
                let survivingEntry = merchantPairEntries.first(where: {
                    MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(candidate.survivingName)
                })
                let mergedEntry = merchantPairEntries.first(where: {
                    MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(candidate.mergedName)
                })
                try await context.client.rpcs.recordMerchantSeparation(
                    pHouseholdId: context.householdId,
                    pNameA: survivingEntry?.bankName ?? candidate.survivingName,
                    pNameB: mergedEntry?.bankName ?? candidate.mergedName
                )
                await loadMerchantPairs(rulesTask: Task { await loadMerchantRules() })
            } catch {
                merchantPairCandidates.insert(candidate, at: min(index, merchantPairCandidates.count))
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    // MARK: - Review: refund links

    /// Remove one suggestion from its group, optimistically (Review
    /// tabs, Dec 2, 2026: `refundSuggestions` is grouped by refund, so
    /// the Dec 1 branch's flat-list remove cannot apply). The card
    /// keeps its remaining candidates; a group left with no candidates
    /// and no picker leaves entirely. Returns the original group and
    /// its index so a failure can put it back exactly.
    private func removeSuggestionFromGroup(_ suggestion: RefundSuggestion) -> (group: RefundSuggestionGroup, index: Int)? {
        guard let index = refundSuggestions.firstIndex(where: { $0.refund.id == suggestion.refund.id }) else { return nil }
        let group = refundSuggestions[index]
        let remaining = group.candidates.filter { $0 != suggestion }
        if remaining.isEmpty && group.pickerCandidates.isEmpty {
            refundSuggestions.remove(at: index)
        } else {
            refundSuggestions[index] = RefundSuggestionGroup(refund: group.refund, candidates: remaining, pickerCandidates: group.pickerCandidates)
        }
        return (group, index)
    }

    /// Put back a group removed by `removeSuggestionFromGroup`: replace
    /// the (possibly filtered) group still standing for that refund,
    /// or re-insert at its old spot when it left entirely.
    private func restoreSuggestionGroup(_ group: RefundSuggestionGroup, at index: Int) {
        if let current = refundSuggestions.firstIndex(where: { $0.refund.id == group.refund.id }) {
            refundSuggestions[current] = group
        } else {
            refundSuggestions.insert(group, at: min(index, refundSuggestions.count))
        }
    }

    /// Link one refund to its purchase (audit, Dec 1, 2026):
    /// optimistic, like resolveDuplicate — the old `guarded()`
    /// path held the Link button greyed (0.6 opacity, disabled)
    /// through the RPC plus a full `refreshReview()`, the same lag
    /// the Nov 29 duplicate fix removed. Now the suggestion leaves
    /// at once and the success toast shows at once; the RPC runs
    /// and the refresh follows it. Only a failure brings the
    /// suggestion back (at its old spot) with a RED toast. The
    /// synchronous removal is the double-tap guard — a second tap
    /// finds the suggestion already gone. Closed-week guard
    /// (owner, Dec 3, 2026 — v1) is kept: the pre-check runs
    /// BEFORE the optimistic remove, like resolveDuplicate, and
    /// the backstop runs through runGuardedRPC.
    public func linkRefund(_ suggestion: RefundSuggestion, confirmClosedWeek: Bool = false) async {
        // Closed-week guard (owner, Dec 3, 2026 — v1): BOTH weeks
        // the server guards (Dec 3, 2026 — R-N2) — the refund's
        // week and the purchase's week, earliest closed one named.
        // Before the optimistic remove, like resolveDuplicate.
        if !confirmClosedWeek, let closed = await closedWeek(forDates: [suggestion.refund.date, suggestion.purchase.date], householdId: context.householdId, postgrest: context.client.postgrest) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .linkRefund(refund: suggestion.refund, purchase: suggestion.purchase))
            return
        }
        guard let removed = removeSuggestionFromGroup(suggestion) else { return }
        succeed("Refund linked to its purchase.")
        do {
            let applied = try await runGuardedRPC(suggestion.refund, mutation: .linkRefund(refund: suggestion.refund, purchase: suggestion.purchase)) {
                _ = try await context.client.rpcs.linkRefund(
                    pRefundId: suggestion.refund.id,
                    pPurchaseId: suggestion.purchase.id,
                    pConfirmClosedWeek: confirmClosedWeek
                )
            }
            guard applied else {
                // Backstop offered the closed-week confirm; the link
                // did not apply, so the suggestion comes back.
                restoreSuggestionGroup(removed.group, at: removed.index)
                return
            }
            onWeekMathChanged?()
            // Dec 5, 2026 — audit S2: the lightweight review
            // refresh, never the full refresh() — every other
            // resolver does this (the full reload ran behind every
            // resolve and froze the page after the toast).
            await refreshReview(force: true)
        } catch {
            restoreSuggestionGroup(removed.group, at: removed.index)
            toast = Toast(message: userMessage(for: error), kind: .error)
        }
    }

    /// Link from the "Link to a purchase" picker: the same
    /// `link_refund` RPC, no new server logic. A bigger purchase
    /// counts as a partial refund — the server fit check is the
    /// guard, and a refused link surfaces as the Could Not Link
    /// error, never a success toast.
    public func linkRefundToPurchase(refund: Transaction, purchase: Transaction, confirmClosedWeek: Bool = false) async {
        // Closed-week guard (owner, Dec 3, 2026 — v1): BOTH weeks
        // the server guards (Dec 3, 2026 — R-N2).
        if !confirmClosedWeek, let closed = await closedWeek(forDates: [refund.date, purchase.date], householdId: context.householdId, postgrest: context.client.postgrest) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .linkRefund(refund: refund, purchase: purchase))
            return
        }
        await guarded("link-\(refund.id.uuidString)|\(purchase.id.uuidString)", title: "Could Not Link") {
            let applied = try await runGuardedRPC(refund, mutation: .linkRefund(refund: refund, purchase: purchase)) {
                _ = try await context.client.rpcs.linkRefund(
                    pRefundId: refund.id,
                    pPurchaseId: purchase.id,
                    pConfirmClosedWeek: confirmClosedWeek
                )
            }
            guard applied else { return }
            succeed("Refund linked to its purchase.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        }
    }

    /// Unlink a refund from the Decided tab's Linked Refunds list
    /// (owner, Dec 2, 2026 — Review tabs): the same
    /// `unlink_refund` RPC the Transactions Actions sheet already
    /// calls — admin-only, and the server refuses when the refund
    /// already restored a week or has a pending held amount, so a
    /// refusal surfaces verbatim as a red toast and the row comes
    /// back. On success the refund returns to the Pending tab as
    /// unlinked, and week math recomputes (an unlinked refund nets
    /// against the week it is dated in). Optimistic, like Keep
    /// Both: the row leaves at once, a failure puts it back.
    public func unlinkLinkedRefund(_ linked: LinkedRefund, confirmClosedWeek: Bool = false) async {
        guard let index = linkedRefunds.firstIndex(where: { $0.id == linked.id }) else { return }
        let key = "unlink-\(linked.refund.id.uuidString)"
        guard claimBusyKey(key) else { return }
        defer { releaseBusyKey(key) }
        // Closed-week guard (owner, Dec 3, 2026 — v1): BOTH weeks
        // the server guards (Dec 3, 2026 — R-N2) — the refund's
        // week and the linked purchase's week when it is loaded.
        // Before the optimistic remove, like resolveDuplicate.
        if !confirmClosedWeek {
            var dates = [linked.refund.date]
            if let purchase = linked.purchase { dates.append(purchase.date) }
            if let closed = await closedWeek(forDates: dates, householdId: context.householdId, postgrest: context.client.postgrest) {
                pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .unlinkRefund(refund: linked.refund))
                return
            }
        }
        linkedRefunds.remove(at: index)
        do {
            try await context.client.rpcs.unlinkRefund(pRefundId: linked.refund.id, pConfirmClosedWeek: confirmClosedWeek)
            succeed("Refund unlinked.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        } catch {
            linkedRefunds.insert(linked, at: min(index, linkedRefunds.count))
            // Dec 3, 2026 — N-F2: name the week the server
            // refused on (parsed from its message), not the
            // refund's week — the purchase's week may be the
            // closed one.
            if let message = closedWeekRefusalMessage(error) {
                let week = ClosedWeek.fromServerMessage(message)
                    ?? MoneyFormat.sunday(for: linked.refund.date).map { ClosedWeek(weekStart: $0) }
                if let week {
                    pendingClosedWeek = ClosedWeekConfirm(week: week, mutation: .unlinkRefund(refund: linked.refund))
                } else {
                    toast = Toast(message: userMessage(for: error), kind: .error)
                }
            } else {
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    /// Dismissals stick — a dismissed pair is never suggested again.
    /// There is NO undismiss: a wrongly dismissed pair can still be
    /// hand-linked from Actions → Link to Purchase. Optimistic,
    /// like linkRefund above (audit, Dec 1, 2026): the old
    /// `guarded()` path greyed the Dismiss button through the RPC
    /// plus a full `refresh()` and answered a successful dismiss
    /// with silence — the card just vanished. Now the suggestion
    /// leaves at once with a success toast; a failure brings it
    /// back with a RED toast.
    public func dismissSuggestion(_ suggestion: RefundSuggestion) async {
        guard let removed = removeSuggestionFromGroup(suggestion) else { return }
        succeed("Suggestion dismissed.")
        Task {
            do {
                try await context.client.rpcs.dismissRefundLinkSuggestion(
                    pRefundId: suggestion.refund.id,
                    pPurchaseId: suggestion.purchase.id
                )
                // Dec 5, 2026 — audit S2: the lightweight review
                // refresh, never the full refresh() (see linkRefund
                // above).
                await refreshReview(force: true)
            } catch {
                restoreSuggestionGroup(removed.group, at: removed.index)
                toast = Toast(message: userMessage(for: error), kind: .error)
            }
        }
    }

    /// Decide where a dismissed refund's money goes (owner, Dec 9,
    /// 2026 — refund choose-category): the user picks one of all
    /// funds on the account. Spending keeps the refund netting
    /// against week charges as today; every other destination moves
    /// the money there and stops it netting, so it cannot count
    /// twice. The decision is final, like a split-refund decision.
    /// Optimistic, like resolveSplitRefundReview: the card leaves
    /// the pending list and the success toast shows at once, the
    /// RPC runs in the background, and the refresh follows it;
    /// only a failure brings the card back with the error.
    public func decideRefundDestination(refund: Transaction, destination: RefundDestination, fundId: UUID? = nil, confirmClosedWeek: Bool = false) async {
        // Closed-week guard (owner, Dec 3, 2026 — v1): the server
        // guards the refund's dated week; the client pre-checks it
        // before the optimistic remove, like linkRefund.
        if !confirmClosedWeek, let closed = await closedWeekFor(refund) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .decideRefundDestination(refund: refund, destination: destination, fundId: fundId))
            return
        }
        guard let groupIndex = refundSuggestions.firstIndex(where: { $0.refund.id == refund.id }) else { return }
        let group = refundSuggestions[groupIndex]
        refundSuggestions.remove(at: groupIndex)
        // The answer shows in Decided Refund Destinations at once
        // (top of the list), and the refresh that follows replaces
        // it with the server row.
        let decided = RefundDestinationDecision(
            id: UUID(), householdId: context.householdId, refundId: refund.id,
            destination: destination, fundId: fundId, decidedBy: nil,
            decidedAt: ISO8601DateFormatter().string(from: Date())
        )
        decidedRefundDestinations.insert(decided, at: 0)
        decidedRefundDestinationTransactions[refund.id] = refund
        let destinationLabel: String = {
            if destination == .eventFund, let fundId, let fund = activeEventFunds.first(where: { $0.id == fundId }) {
                return fund.name
            }
            return destination.label
        }()
        succeed("Refund goes to \(destinationLabel).")
        do {
            let applied = try await runGuardedRPC(refund, mutation: .decideRefundDestination(refund: refund, destination: destination, fundId: fundId)) {
                _ = try await context.client.rpcs.decideRefundDestination(
                    pRefundId: refund.id,
                    pDestination: destination,
                    pFundId: fundId,
                    pConfirmClosedWeek: confirmClosedWeek
                )
            }
            guard applied else {
                // Backstop offered the closed-week confirm; the
                // decision did not apply, so the card comes back.
                refundSuggestions.insert(group, at: min(groupIndex, refundSuggestions.count))
                decidedRefundDestinations.removeAll { $0.refundId == refund.id }
                decidedRefundDestinationTransactions.removeValue(forKey: refund.id)
                return
            }
            onWeekMathChanged?()
            // The money moved (Extra Spending ledger, event-fund
            // cap, debt, or Tzedaka Available), so the fund and
            // charity loads refresh with the review — the targeted
            // loads, not the full refresh() (the full reload ran
            // behind every resolve and froze the page after the
            // toast, Dec 1, 2026). The Funds page reloads on
            // appear in any case.
            await refreshReview(force: true)
            async let fundLoad: Void = loadFund()
            async let debtLoad: Void = loadDebt()
            async let eventFundsLoad: Void = loadEventFunds()
            async let charityLoad: Void = loadCharity()
            await fundLoad
            await debtLoad
            await eventFundsLoad
            await charityLoad
        } catch {
            refundSuggestions.insert(group, at: min(groupIndex, refundSuggestions.count))
            decidedRefundDestinations.removeAll { $0.refundId == refund.id }
            decidedRefundDestinationTransactions.removeValue(forKey: refund.id)
            toast = Toast(message: userMessage(for: error), kind: .error)
        }
    }

    // MARK: - Trash

    /// Restore via `restore_transaction`: returns the row to its stored
    /// prior state (verified / provisional / reversed). A NULL
    /// prior-state snapshot refuses with "cannot restore: no prior
    /// state recorded", surfaced verbatim.
    public func restoreTransaction(_ transaction: Transaction, confirmClosedWeek: Bool = false) async {
        // Auto-merged shell (owner, Dec 14, 2026): never
        // restorable — the bank row already counts the purchase.
        guard !transaction.isAutoMergedShell else { return }
        // Closed-week guard (owner, Dec 3, 2026 — v1).
        if !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .restore(transaction: transaction))
            return
        }
        await guarded("restore-\(transaction.id.uuidString)", title: "Could Not Restore") {
            let applied = try await runGuardedRPC(transaction, mutation: .restore(transaction: transaction)) {
                try await context.client.rpcs.restoreTransaction(txnId: transaction.id, pConfirmClosedWeek: confirmClosedWeek)
            }
            guard applied else { return }
            succeed("Transaction restored.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        }
    }

    /// Restore a MERGED duplicate from Trash (build 52 — Review
    /// redesign): the merged row was excluded; restoring returns
    /// it to its stored prior state so it counts again. The
    /// resolved list doesn't load the full Transaction rows, so
    /// this restores by the candidate's duplicateTransactionId
    /// directly. The candidate stays resolved — only the
    /// transaction comes back.
    public func restoreResolvedDuplicate(_ candidate: DuplicateCandidate, confirmClosedWeek: Bool = false) async {
        // Closed-week guard (owner, Dec 3, 2026 — v1): the merged
        // row's week, by id (the full row is not loaded).
        if !confirmClosedWeek,
           let closed = await closedWeek(forTransactionIds: [candidate.duplicateTransactionId], householdId: context.householdId, postgrest: context.client.postgrest) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .restoreResolvedDuplicate(candidate: candidate))
            return
        }
        await guarded("restore-\(candidate.duplicateTransactionId.uuidString)", title: "Could Not Restore") {
            do {
                try await context.client.rpcs.restoreTransaction(txnId: candidate.duplicateTransactionId, pConfirmClosedWeek: confirmClosedWeek)
            } catch let error as OnBudgetError {
                if closedWeekRefusalMessage(error) != nil,
                   let closed = await closedWeek(forTransactionIds: [candidate.duplicateTransactionId], householdId: context.householdId, postgrest: context.client.postgrest) {
                    pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .restoreResolvedDuplicate(candidate: candidate))
                    return
                }
                throw error
            }
            succeed("Transaction restored.")
            onWeekMathChanged?()
            await refreshReview(force: true)
        }
    }

    // MARK: - Temporary Allowance (admin only)

    /// The amount is a NEW TOTAL weekly allowance, REPEATING each week
    /// for the chosen 1–4 weeks — not a total split across weeks
    /// (owner, Nov 4). One `set_weekly_allowance_override` row per
    /// week via the kit's multi-week helper; never `add_temp_increase`
    /// (revoked live Nov 9, 2026).
    /// Returns true only when the override was set, so the caller
    /// clears the typed input on success only (F-P1-4).
    public func setTemporaryAllowance(newTotalCents: Int, weeks: Int) async -> Bool {
        var succeeded = false
        let oldTotalCents = currentWeekTotalCents
        await guarded("temp", title: "Could Not Set Allowance") {
            try await context.client.rpcs.setWeeklyAllowanceOverride(
                pHouseholdId: context.householdId,
                firstWeekStart: MoneyFormat.currentSundayNY(),
                pAllowanceCents: newTotalCents,
                weeks: weeks
            )
            // Budget-increased notification (Nov 16, 2026): only
            // when the new total is HIGHER than this week's current
            // total, never on a decrease. The server verifies the
            // stored override matches the new total.
            if let old = oldTotalCents, newTotalCents > old {
                await notifyPush([
                    "type": "budget_increased",
                    "household_id": context.householdId.uuidString,
                    "kind": "temporary",
                    "old_cents": old,
                    "new_cents": newTotalCents,
                    "week_start": MoneyFormat.currentSundayNY(),
                ])
            }
            succeeded = true
            succeed("Weekly allowance set to \(MoneyFormat.formatCents(newTotalCents)) for \(weeks) week(s).")
            // The override sets this week's total, so Available
            // moves — it recomputes.
            onWeekMathChanged?()
            await refreshTargeted([.debtWeek])
        }
        return succeeded
    }
}

/// The week's Purchases count, as a pure count (owner, Dec 9,
/// 2026 — Funds six-row alignment): the same rule Home uses
/// for the Weekly Allowance sheet's Purchases row — a charge
/// that is not reversed and not tagged to an event fund, in
/// the week, Trash filtered out first. Pinned by
/// FundsSpendingBreakdownTests.
enum FundsPurchasesCount {
    static func count(transactions: [Transaction], weekStart: String) -> Int {
        // Dec 16, 2026 (Spending card expand lag): the week test
        // is a lexicographic range compare on the YYYY-MM-DD
        // strings — chronological order for that format — with
        // the week end computed ONCE. The old shape called
        // `AppDates.isInWeek` per transaction, which ran two
        // DateFormatter parses and a Calendar allocation for
        // every row of the whole history, on every read.
        guard let weekEnd = AppDates.addingDays(7, to: weekStart) else { return 0 }
        return transactions.filter {
            !$0.isInTrash
                && $0.countsAsPurchase
                && $0.date >= weekStart
                && $0.date < weekEnd
        }.count
    }
}
