// MARK: - Week breakdown (owner, Dec 2, 2026)
//
// The owner asked to check the week math himself in the app instead
// of asking Muse: one screen showing how a week added up — the debt
// equation, line by line, so every figure can be checked against
// the rows above it:
//
//   Debt at Start of Week
//   − Cleared by Hand / Paid from Extra Fund / Debt Adjusted
//   = Debt After Payments
//   − This Week's Payment
//   − Surplus Paid Toward Debt
//   + Overspent (spending over the allowance after the payment)
//   = Debt at End of Week
//
// The spending that makes the overspend is shown too when it is
// known: the current week's charges come live from compute-week;
// a past week's spending is derived from the stored close only
// when it is exact (see below) and omitted otherwise — never
// recomputed from today's transactions, whose rows may have
// changed since the week closed (a re-tagged row would silently
// rewrite history: the Nov 22, 2026 week closed at $76.57 with
// the $160 Tidewater as an expense, then recomputed to $236.57
// when the row flipped back to a charge).
//
// Derivation (mirrors the server engine, no hardcoding):
//
//   computeWeek (compute-week/engine.mjs): debtPayment =
//   min(D, P, B); baseAvailable = B − debtPayment; overBase =
//   max(0, C − baseAvailable); newDebt = overBase −
//   min(overBase, T); outgoing = (D − debtPayment) + newDebt.
//   The set-aside never feeds newDebt — it only shrinks the
//   surplus (week-close/index.ts: earnedAfterSetAside).
//
//   Close walk (week-close/index.ts): Dws = max(0, Dchain −
//   cuts − payments + adjustments), where payments counts only
//   'clear' and 'extra_fund' rows — a 'surplus' row is NOT
//   subtracted there (it is already netted into the stored
//   outgoing via surplusToDebt). So for a past week:
//   Dws = max(0, start − clear − extraFund + adjustments),
//   overspend = max(0, outgoing − Dws + payment), and the
//   surplus rows are shown as their own deduction after the
//   payment. A week that did not overspend shows no Overspent
//   line (same rule as the ledger).
//
//   A past week's spending C is NOT stored anywhere. It is
//   recovered exactly only when the payment is known: overspent
//   > 0 implies overBase > T, so C = (B − payment) + overspend
//   + T. When the week did not overspend, C = (B − payment) −
//   earnedSurplus with earnedSurplus = stored surplus +
//   surplus rows — but the set-aside (Dec 2, 2026) also feeds
//   that sum and is not stored on the close, so the line is
//   omitted when it is not exact rather than guessed. Older
//   closes have debt_payment_cents NULL: no payment entry is
//   shown for them and nothing is back-derived — the overspend
//   then uses payment 0, which is exact for the live weeks
//   (their rules were Off) and the gap, if any, is the
//   unrecorded payment, never a fabricated number.
//
//   The first close's incoming debt is $0 (nothing before it) —
//   the same rule the ledger uses.

public struct WeekBreakdownLine: Equatable, Sendable {
    public let label: String
    /// Signed cents: negative for deductions, positive for
    /// additions. Start / after-payments / end lines carry their
    /// plain amount.
    public let amountCents: Int
    /// Show an explicit +/− sign (the equation's deductions and
    /// additions); plain lines show the amount bare.
    public let signed: Bool

    public init(label: String, amountCents: Int, signed: Bool = false) {
        self.label = label
        self.amountCents = amountCents
        self.signed = signed
    }
}

public struct WeekBreakdown: Equatable, Sendable, Identifiable {
    public let id: String
    /// The Sunday starting the week ("2026-11-22").
    public let weekStart: String
    /// "Week of Nov 22, 2026".
    public let title: String
    public let lines: [WeekBreakdownLine]
    /// The week's outgoing debt (projected for the current week).
    public let endCents: Int
    public let isCurrent: Bool

    public init(id: String, weekStart: String, title: String, lines: [WeekBreakdownLine], endCents: Int, isCurrent: Bool) {
        self.id = id
        self.weekStart = weekStart
        self.title = title
        self.lines = lines
        self.endCents = endCents
        self.isCurrent = isCurrent
    }
}

public enum WeekBreakdownBuilder {
    /// The current (open) week, from the live compute-week result
    /// plus the debt payments / adjustments already loaded for the
    /// card. Nil when the server predates the debt payment
    /// (debtPaymentCents nil): B and the end figure cannot be
    /// derived without it, so no current-week block is shown
    /// rather than a wrong one.
    public static func currentWeek(
        week: WeekResult,
        startCents: Int?,
        payments: [DebtPayment],
        adjustments: [DebtAdjustment]
    ) -> WeekBreakdown? {
        guard let payment = week.debtPaymentCents else { return nil }
        let start = startCents ?? 0
        let clears = payments
            .filter { $0.weekStart == week.weekStart && $0.source == "clear" }
            .reduce(0) { $0 + $1.amountCents }
        let extraFund = payments
            .filter { $0.weekStart == week.weekStart && $0.source == "extra_fund" }
            .reduce(0) { $0 + $1.amountCents }
        let adjusted = adjustments
            .filter { $0.weekStart == week.weekStart }
            .reduce(0) { $0 + $1.amountCents }
        // carriedDebtCents is the engine's D (Dws) — the debt
        // after this week's clears, already clamped at 0.
        let dws = week.carriedDebtCents
        // Base Allowance, recovered from the server's net figure
        // (Dec 3, 2026 — H-N2): baseAvailableCents is B − payment
        // − totalDeduction, where the Model B deduction is
        // max(target, moved) + debtAllowance when the set-aside is
        // ON, or the whole allowanceOut when it is OFF. The target
        // is weeklySetAsideCents (0 when OFF), the moves are
        // allowanceToFundCents, and the debt-allowance payments
        // are allowanceOut − moves — all on WeekResult, the same
        // split the Weekly sheet's rows use. The old
        // baseAvailable + payment + target recovered B only when
        // no manual move exceeded the target and no debt payment
        // came from the allowance. On an older server (no
        // allowance_to_fund_cents key) the stacked Model A math
        // applies: target + allowanceOut.
        let setAsideDeduction: Int
        let debtAllowance: Int
        if let transfers = week.allowanceToFundCents {
            let moved = min(max(transfers, 0), week.allowanceOutCents)
            setAsideDeduction = max(week.weeklySetAsideCents, moved)
            debtAllowance = max(0, week.allowanceOutCents - moved)
        } else {
            setAsideDeduction = week.weeklySetAsideCents
            debtAllowance = week.allowanceOutCents
        }
        let base = week.baseAvailableCents + payment + setAsideDeduction + debtAllowance
        let charges = week.chargesCents
        let temp = week.tempCents
        let overBase = max(0, charges - (base - payment))
        let newDebt = overBase - min(overBase, temp)
        let end = dws - payment + newDebt

        var lines: [WeekBreakdownLine] = []
        if startCents != nil {
            lines.append(WeekBreakdownLine(label: "Debt at Start of Week", amountCents: start))
        }
        if clears > 0 {
            lines.append(WeekBreakdownLine(label: "Cleared by Hand", amountCents: -clears, signed: true))
        }
        if extraFund > 0 {
            lines.append(WeekBreakdownLine(label: "Paid from Extra Fund", amountCents: -extraFund, signed: true))
        }
        if adjusted != 0 {
            lines.append(WeekBreakdownLine(label: "Debt Adjusted", amountCents: adjusted, signed: true))
        }
        if dws != start {
            lines.append(WeekBreakdownLine(label: "Debt After Payments", amountCents: dws))
        }
        lines.append(WeekBreakdownLine(label: "This Week's Payment", amountCents: -payment, signed: true))
        lines.append(WeekBreakdownLine(label: "Spending So Far", amountCents: charges))
        lines.append(WeekBreakdownLine(label: "Base Allowance", amountCents: base))
        if temp > 0 {
            lines.append(WeekBreakdownLine(label: "Temporary Increase", amountCents: temp, signed: true))
        }
        // The set-aside line prints the same total the base was
        // recovered with (Dec 3, 2026 — H-N2): max(target, moved),
        // not the target alone — so the lines reconcile in exactly
        // the cases Model B was built for. Shown only when the
        // set-aside is on with a target (weeklySetAsideCents > 0);
        // when it is off, the manual moves are plain allowance
        // outflows, not a set-aside.
        if week.weeklySetAsideCents > 0 {
            lines.append(WeekBreakdownLine(label: "Set Aside for Extra Spending", amountCents: setAsideDeduction))
        }
        lines.append(WeekBreakdownLine(label: "Overspent", amountCents: newDebt, signed: true))
        lines.append(WeekBreakdownLine(label: "Debt at End of Week", amountCents: end))
        return WeekBreakdown(
            id: week.weekStart, weekStart: week.weekStart,
            title: "Week of \(MoneyFormat.fmtLong(week.weekStart))",
            lines: lines, endCents: end, isCurrent: true
        )
    }

    /// One breakdown per closed week, newest first, from the
    /// stored closes plus the debt payments / adjustments. The
    /// incoming debt of a week is the prior close's outgoing
    /// ($0 for the oldest close).
    public static func pastWeeks(
        closes: [WeekClose],
        payments: [DebtPayment],
        adjustments: [DebtAdjustment]
    ) -> [WeekBreakdown] {
        // Walk oldest-first so each week's "previous balance" is
        // the close before it, then present newest-first.
        let ascending = closes.sorted { $0.weekStart < $1.weekStart }
        var built: [WeekBreakdown] = []
        for (index, close) in ascending.enumerated() {
            let start = index == 0 ? 0 : ascending[index - 1].outgoingDebtCents
            let weekPayments = payments.filter { $0.weekStart == close.weekStart }
            let clears = weekPayments.filter { $0.source == "clear" }.reduce(0) { $0 + $1.amountCents }
            let extraFund = weekPayments.filter { $0.source == "extra_fund" }.reduce(0) { $0 + $1.amountCents }
            let surplus = weekPayments.filter { $0.source == "surplus" }.reduce(0) { $0 + $1.amountCents }
            let adjusted = adjustments
                .filter { $0.weekStart == close.weekStart }
                .reduce(0) { $0 + $1.amountCents }
            // The walk's Dws: only 'clear' and 'extra_fund'
            // reduce the incoming debt; a 'surplus' row is
            // already inside the stored outgoing.
            let dws = max(0, start - clears - extraFund + adjusted)
            let payment = close.debtPaymentCents
            let overspend = max(0, close.outgoingDebtCents - dws + (payment ?? 0))
            let end = close.outgoingDebtCents
            // Spending is recovered only when it is exact (see
            // the header): payment known, base stored, and the
            // week overspent (overBase > T, so the temp cover is
            // the stored T in full).
            var charges: Int? = nil
            if let payment, let base = close.baseAllowanceCents, overspend > 0 {
                charges = (base - payment) + overspend + (close.tempIncreaseCents ?? 0)
            }

            var lines: [WeekBreakdownLine] = []
            lines.append(WeekBreakdownLine(label: "Debt at Start of Week", amountCents: start))
            if clears > 0 {
                lines.append(WeekBreakdownLine(label: "Cleared by Hand", amountCents: -clears, signed: true))
            }
            if extraFund > 0 {
                lines.append(WeekBreakdownLine(label: "Paid from Extra Fund", amountCents: -extraFund, signed: true))
            }
            if adjusted != 0 {
                lines.append(WeekBreakdownLine(label: "Debt Adjusted", amountCents: adjusted, signed: true))
            }
            if dws != start {
                lines.append(WeekBreakdownLine(label: "Debt After Payments", amountCents: dws))
            }
            if let payment {
                lines.append(WeekBreakdownLine(label: "This Week's Payment", amountCents: -payment, signed: true))
            }
            if surplus > 0 {
                lines.append(WeekBreakdownLine(label: "Surplus Paid toward Debt", amountCents: -surplus, signed: true))
            }
            if let charges {
                lines.append(WeekBreakdownLine(label: "Spending So Far", amountCents: charges))
            }
            if let base = close.baseAllowanceCents {
                lines.append(WeekBreakdownLine(label: "Base Allowance", amountCents: base))
            }
            if let temp = close.tempIncreaseCents, temp > 0 {
                lines.append(WeekBreakdownLine(label: "Temporary Increase", amountCents: temp, signed: true))
            }
            if overspend > 0 {
                lines.append(WeekBreakdownLine(label: "Overspent", amountCents: overspend, signed: true))
            }
            lines.append(WeekBreakdownLine(label: "Debt at End of Week", amountCents: end))
            built.append(WeekBreakdown(
                id: close.weekStart, weekStart: close.weekStart,
                title: "Week of \(MoneyFormat.fmtLong(close.weekStart))",
                lines: lines, endCents: end, isCurrent: false
            ))
        }
        return Array(built.reversed())
    }
}
