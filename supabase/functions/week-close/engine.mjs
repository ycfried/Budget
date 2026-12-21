// Household Budget — shared budget engine (pure, no I/O, no dependencies).
// Spec: Household Budget — Revised iOS Spec (v2) FINAL, Part A2/A4.
// All amounts are INTEGER CENTS. Never use floating point for money.
// This module is used by the server (Edge Functions) and, for display
// only, by clients. The server is the only authority for budget math.
//
// Canonical inputs for one week (all cents, all >= 0):
//   B    base allowance for the week
//   T    active temporary increment for the week (unused portion earns nothing)
//   R    fund returns to Spending for the week (Dec 6, 2026 — money
//        taken out of the Extra Spending fund back into the week's
//        allowance; covers charges AFTER base and BEFORE temp, and
//        unlike T its UNUSED portion DOES become surplus)
//   D    incoming debt carried into the week
//   C    normal charges for the week (eligible charges net of linked refunds,
//        floored at 0; a refund that arrives after a week locks follows A4
//        refund restoration — it never becomes credit here)
//   S    set-aside / allowance outflows for the week (Dec 20, 2026
//        capacity rule): money that left the week's allowance for
//        Extra Spending (weekly target + manual transfers) or as a
//        manual debt payment from the allowance. It is a slice of
//        the SAME base, so it reduces the capacity charges can use:
//        capacity = B - debt payment - S. Callers pass S only for
//        weeks starting 2026-11-29 or later (owner, Dec 20, 2026:
//        the Dec 13 correction extended to the Nov 29 and Dec 6
//        weeks, whose slices were likewise missing from capacity;
//        Nov 29's slice is Model B max(target, moved), Dec 6+ is
//        additive target + moved, plus allowance debt payments).
//        Earlier weeks keep the old surplus-netting model so
//        history is never silently rewritten. Default 0 = old
//        behaviour exactly.
//
// There is NO refund-credit model in this engine. There are no
// carried-in credit, excess-credit, credit-coverage, or outgoing
// credit inputs or outputs. The old credit model (and the deferred
// refund question built on it) is MOOT under the FINAL spec and has
// been retired, not answered. Dashboard
// available = base_available + T + R - C (FINAL A2, R added Dec 6,
// 2026). Note this formula includes unused T in "available" even
// though unused T earns no surplus (see the $100-temp / $300-spend
// fixture: surplus $75, available $175). That is the spec formula,
// kept literally. Unused R, unlike unused T, DOES earn surplus (see
// computeWeek step 7 below) — a return is real money back in the
// week, not a temporary grant, so it must never be lost at close.
//
// Refund restoration lives in restoration.mjs (pure simulation), not
// here. This file also carries the transaction-counting rules shared
// by compute-week and week-close so both functions filter rows
// identically. Payment and cash-back kinds are defined by the S3
// workstream; this engine excludes them by kind string whether or
// not the database kind check has been extended yet.

export const ENGINE_SPEC = 'FINAL A2/A4 (B,T,R,D,C)';

export function computeWeek(input) {
  const B = int(input.B);
  const T = int(input.T);
  const R = int(input.R);
  const D = int(input.D);
  const C = int(input.C);
  const S = int(input.S);
  // Unknown fields (including any legacy credit fields a stale caller
  // sends) are deliberately IGNORED, never read into the math. A stale
  // caller therefore cannot reintroduce refund credit through this function.

  // Debt payment P (Carried Debt fund, build 29, Nov 15, 2026): the
  // base allowance pays at most P toward the incoming debt; the rest
  // of the debt carries on. P defaults to D — the pre-build-29
  // behaviour, where the base absorbs the whole debt — so callers
  // that do not pass P (and every existing test) see exactly the old
  // numbers. The effective payment is capped at D (no overpaying)
  // and at B (the base is the only money the payment comes from;
  // a fixed-$ rule larger than the base pays at most the base).
  // ALL (owner, Dec 2, 2026) is the one exception: the payment is
  // the whole remaining debt even when it exceeds the base, so the
  // caller passes uncappedDebtPayment: true and the B cap is
  // skipped. The week's Available goes negative by the excess and
  // the excess returns as new debt at the close (overBase grows by
  // it) — so with no temporary increase the outgoing debt is
  // IDENTICAL to %100; ALL does not clear debt faster. What it
  // buys is the payment recorded in full and Remaining After This
  // Week at $0. One caveat: a temporary increase in the same week
  // can absorb part of the excess through overBase (coveredTemp),
  // so with a temp the debt can end up lower than under %100 —
  // the temp-never-pays-old-debt rule is bent for that week only.
  // A fund return in the same week does the same through
  // coveredReturn (Dec 6, 2026) — it covers charges first, so the
  // excess debt that would have been new debt never forms.
  // Every other caller omits the flag and sees exactly the old
  // numbers.
  const Praw = input.P == null ? D : int(input.P);
  const debtPayment = input.uncappedDebtPayment ? Math.min(D, Praw) : Math.min(D, Praw, B);
  // 1. Debt remaining after this week's payment (before new debt).
  const carriedDebt = D - debtPayment;
  // 2. Base capacity left after paying debt and the set-aside
  // slice (S). Can go negative when payment + set-aside exceed
  // the base; the excess is over-base (step 4) and becomes new
  // debt unless returns/temp cover it — the allocation was
  // credited to the fund, so the week owes it back.
  const baseAvailable = B - debtPayment - S;
  // 3. Charges covered by base.
  const coveredBase = Math.min(C, baseAvailable);
  // 4. Charges above base.
  const overBase = C - coveredBase;
  // 5. Fund returns cover next (Dec 6, 2026): AFTER base, BEFORE
  //    temp. A return is money back in the week, so it covers
  //    charges the base could not — and, unlike temp, its unused
  //    portion is NOT lost (see step 7). P above is computed from
  //    the ORIGINAL B and is unaffected by R: a return never pays
  //    the incoming debt down, it only adds to this week's
  //    capacity. (A fund payment toward the debt is a different
  //    path — debtPaymentsAfterClose reduces D itself.)
  const coveredReturn = Math.min(overBase, R);
  // 6. Charges above base + returns.
  const overReturn = overBase - coveredReturn;
  // 7. Temporary increment covers next (never pays down earlier debt,
  //    and never covers carriedDebt — it only covers overReturn).
  const coveredTemp = Math.min(overReturn, T);
  // 8. New debt.
  const newDebt = overReturn - coveredTemp;

  const outgoingDebt = carriedDebt + newDebt;
  // Earned surplus: unspent base PLUS unspent returns. Unused temp
  // still earns nothing (step 7) — but an unspent return is real
  // money that came back into the week, so it flows to debt first
  // and then to the fund at close, exactly like unspent base. The
  // money is never lost.
  const earnedSurplus = baseAvailable - coveredBase + (R - coveredReturn);
  // Dashboard "available this week". Can be negative.
  const available = baseAvailable + T + R - C;

  return {
    B, T, R, D, C, S,
    debtPayment,
    carriedDebt,
    baseAvailable,
    coveredBase,
    overBase,
    coveredReturn,
    overReturn,
    coveredTemp,
    newDebt,
    outgoingDebt,
    earnedSurplus,
    available,
  };
}

// Debt repayment rule (Carried Debt fund, build 29, Nov 15, 2026):
// the weekly payment toward the incoming debt, from the base
// allowance ONLY — temporary increases never feed it (owner's
// numbers are all base-only). mode: 'percent' — percentBp basis
// points of B; 'fixed' — fixedCents per week; 'off' — no payment;
// 'all' — the whole remaining debt (needs debtCents; falls back to
// B when the caller does not carry it — the refund-restoration
// simulation only; the real payment is never capped silently).
// Returns the RULE amount (uncapped); callers cap it at D and B via
// computeWeek's P input. A null rule (the debt_settings table not
// yet migrated) means the OLD behaviour — the caller passes no P at
// all, it does not call this.
export function debtRulePayment(rule, baseCents, debtCents) {
  if (rule == null || rule.mode === 'off') return 0;
  const B = int(baseCents);
  if (rule.mode === 'percent') {
    const bp = int(rule.percentBp);
    if (bp < 0 || bp > 10000) throw new Error('engine: percentBp must be between 0 and 10000');
    return Math.floor((B * bp) / 10000);
  }
  if (rule.mode === 'fixed') return int(rule.fixedCents);
  // ALL (owner, Dec 2, 2026): the rule amount is the whole
  // remaining debt, so the caller must pass it — compute-week and
  // the week-close walk do. A caller that does not carry the
  // week's debt (the refund-restoration simulation, which only
  // models a payment figure) falls back to the base: the payment
  // is at most the base there, and closed weeks use their stored
  // payment anyway. The real payment is never capped silently —
  // both real callers pass D.
  if (rule.mode === 'all') return debtCents == null ? B : int(debtCents);
  throw new Error(`engine: unknown debt rule mode ${String(rule.mode)}`);
}

// Debt payments after a close (Carried Debt fund, build 29): the
// same window as restorationDebtCutsAfterClose — payments posted
// after the latest close's week and up to the requested week.
// 'extra_fund', 'clear' AND 'allowance' payments reduce the
// incoming debt (owner, Dec 2, 2026 — allowance as a funding
// source: a manual payment from the week's allowance pays the
// debt down the same way a fund payment does); 'surplus_release'
// payments (Dec 9, 2026) do too — a release-time payment is dated
// to the current week at release time, so it must reduce the live
// balance and the walk's chain exactly like a manual payment, or
// the next close would re-inflate the debt by the payment.
// 'surplus' payments are already inside the close that recorded
// them (the close stores outgoing net of the surplus payment), so
// they are never subtracted here — subtracting them would count
// the same payment twice.
export function debtPaymentsAfterClose(payments, latestCloseWeekStart, weekStart) {
  return (payments ?? [])
    .filter((p) => (p.source === 'extra_fund' || p.source === 'clear' || p.source === 'allowance' || p.source === 'surplus_release')
      && (latestCloseWeekStart == null || p.week_start > latestCloseWeekStart)
      && (weekStart == null || p.week_start <= weekStart))
    .reduce((s, p) => s + (p.amount_cents ?? 0), 0);
}

// Manual debt adjustments (Add / Set Carried Debt, build 41): the
// same window as debtPaymentsAfterClose — adjustments dated after
// the latest close's week and up to the requested week. Unlike
// payments there is no source filter: every adjustment counts, and
// the amount is a SIGNED delta (+ = added, − = a Set below the
// current balance), so the sum can be negative. Mirrors the SQL in
// supabase/add-set-debt.sql (debt_balance_cents) exactly.
export function debtAdjustmentsAfterClose(rows, latestCloseWeekStart, weekStart) {
  return (rows ?? [])
    .filter((r) => (latestCloseWeekStart == null || r.week_start > latestCloseWeekStart)
      && (weekStart == null || r.week_start <= weekStart))
    .reduce((s, r) => s + (r.amount_cents ?? 0), 0);
}

// Partial debt clear (build 30, task K): how much of the current
// balance a clear_debt call writes off. Mirrors the SQL in
// supabase/partial-debt-clear.sql exactly — same refusals, same
// floor. opts: exactly one of { amountCents } or { percentBp };
// neither means clear all. A partial clear WRITES OFF that part
// of the debt (a 'clear' debt_payments row, same audit trail as a
// full clear); it is NOT a payment from the Extra Fund. The balance
// after the clear is balance - cleared, never below zero; an amount
// larger than the balance is refused (never silently partial).
// Percent is basis points of the CURRENT balance at call time,
// floored like debtRulePayment above. Throws on any refusal.
export function computePartialClear(balanceCents, opts = {}) {
  const balance = int(balanceCents);
  if (balance <= 0) throw new Error('engine: there is no debt to clear');
  const hasAmount = opts.amountCents !== null && opts.amountCents !== undefined;
  const hasPercent = opts.percentBp !== null && opts.percentBp !== undefined;
  if (hasAmount && hasPercent) {
    throw new Error('engine: specify an amount or a percentage, not both');
  }
  let cleared;
  if (hasAmount) {
    // Validate the raw value first, so a negative or fractional
    // amount gets the specific refusal (not int()'s generic one) —
    // same order as the SQL, which checks <= 0 before anything else.
    if (!Number.isInteger(opts.amountCents) || opts.amountCents <= 0) {
      throw new Error('engine: amount must be positive');
    }
    cleared = int(opts.amountCents);
    if (cleared > balance) {
      throw new Error(`engine: amount exceeds remaining debt: ${balance} cents`);
    }
  } else if (hasPercent) {
    if (!Number.isInteger(opts.percentBp) || opts.percentBp < 1 || opts.percentBp > 10000) {
      throw new Error('engine: percent must be between 1 and 10000 basis points');
    }
    const bp = int(opts.percentBp);
    cleared = Math.floor((balance * bp) / 10000);
    if (cleared <= 0) throw new Error('engine: percentage clears nothing at this balance');
  } else {
    cleared = balance;
  }
  return { clearedCents: cleared, remainingCents: Math.max(0, balance - cleared) };
}

function int(v) {
  const n = Number(v ?? 0);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 0) {
    throw new Error(`engine: expected a non-negative integer cents value, got ${String(v)}`);
  }
  return n;
}

// ---------------------------------------------------------------------------
// Transaction counting rules (FINAL A4/A7, audit P0-12, P1-5).
// A row is a plain object with: amount_cents, kind, state, excluded,
// fund_allocation_cents, event_fund_id. These helpers are pure and shared by
// compute-week and week-close; neither function invents its own filter.
// ---------------------------------------------------------------------------

// True when the row must be excluded from ALL week math.
export function isExcludedFromMath(t) {
  if (!t) return true;
  if (t.excluded === true) return true;
  if (t.state === 'reversed') return true;
  // Payment and cash-back kinds are never week spending (A7: cash-back
  // statement credits are not refunds; excluded by default, admin
  // reclassifies via the reclassify_transaction RPC, after which the
  // row counts under its CURRENT kind).
  if (t.kind === 'payment' || t.kind === 'cashback') return true;
  // delta3: transfers between the household's own accounts never count
  // toward weekly spending, refunds, or restoration, either direction.
  if (t.kind === 'transfer') return true;
  // Refund-classification fix (Nov 5, 2026): income is money received,
  // never week spending — explicit here so a future walk cannot
  // accidentally count it (chargeContribution already returns 0 for
  // non-charge kinds, but the exclusion is the stated rule).
  if (t.kind === 'income') return true;
  // F-1 (owner rule, Nov 23, 2026): a PENDING/provisional refund
  // counts RIGHT AWAY, exactly like a pending charge (owner, Nov 22:
  // "pending transactions count toward the totals immediately").
  // The old rule excluded provisional refunds from week math until
  // they posted; that is gone. A provisional refund that later
  // disappears is auto-reversed by the Plaid removed[] path
  // (plaid-sync routes it through exclude_transaction, F-14), so
  // its effect leaves the totals the same way a vanished pending
  // charge does. Refunds still contribute 0 via chargeContribution
  // (below) — they are applied only via linkage / the unlinked
  // walk in compute-week and week-close, never by blindly netting
  // every negative row.
  return false;
}

// True for a pending refund row (used for the excluded-total display).
export function isPendingRefund(t) {
  if (!t || t.excluded === true || t.state === 'reversed') return false;
  return t.kind === 'refund' && t.state === 'provisional';
}

// Absolute cents of pending refunds in a row set (for reporting
// only). F-1 (Nov 23, 2026): the name is legacy — pending refunds
// are no longer "excluded" from C, they COUNT toward it (see
// isExcludedFromMath above), so this sum is the pending-refund
// cents that ARE counted in the week's math, reported for display.
// Kept (same arithmetic) so existing callers and tests keep working.
export function pendingRefundExcludedCents(rows) {
  return (rows ?? [])
    .filter(isPendingRefund)
    .reduce((s, t) => s + Math.abs(t.amount_cents ?? 0), 0);
}

// True for a posted refund row (posted = state 'verified').
export function isPostedRefund(t) {
  if (!t || t.excluded === true || t.state === 'reversed') return false;
  return t.kind === 'refund' && t.state === 'verified';
}

// Contribution of a charge row to a week's C: amount net of the portion
// allocated to the Extra Fund. Refunds, payments, cash-back, excluded
// and reversed rows contribute 0 here — refunds are applied only via
// linkage (open weeks) or restoration (locked weeks), never by
// blindly netting every negative row.
// Event funds (owner, Nov 28, 2026 — core): a charge tagged to an
// event fund contributes 0 to weekly spending — it counts against
// the fund, not the week. The tag is a plain column
// (transactions.event_fund_id), so rows fetched before the column
// existed simply have it undefined and count as before.
// Split transactions (owner, Dec 1, 2026): a purchase split between
// Spending and Tzedaka carries its parts as `split_parts` (an array
// of { destination, amount_cents }, attached by the caller from
// split_allocations). When parts exist, the row's own single type is
// IGNORED: only the Spending parts count against the weekly
// allowance — the Tzedaka parts count as gifts, never as spending.
// A split purchase never also carries a fund allocation or an
// event-fund tag (set_transaction_split refuses those), so the
// split branch below never meets fund_allocation_cents.
export function chargeContribution(t) {
  if (isExcludedFromMath(t)) return 0;
  if (t.event_fund_id != null) return 0;
  if (t.kind === 'charge' || t.kind === 'fund_charge') {
    if (hasSplit(t)) return splitSpendingCents(t);
    return (t.amount_cents ?? 0) - (t.fund_allocation_cents ?? 0);
  }
  return 0;
}

// Split-transaction helpers (owner, Dec 1, 2026 — see
// chargeContribution above). Parts are attached by the caller;
// a row without split_parts is unsplit and behaves exactly as
// before. Amounts are floored at 0 per part (defensive: the RPC
// guarantees positive parts that sum to the row's amount).
export function splitParts(t) {
  return Array.isArray(t?.split_parts) ? t.split_parts : [];
}
export function hasSplit(t) {
  return splitParts(t).length > 0;
}
export function splitSpendingCents(t) {
  return splitParts(t)
    .filter((p) => p && p.destination === 'spending')
    .reduce((s, p) => s + Math.max(0, Math.floor(p.amount_cents ?? 0)), 0);
}
export function splitTzedakaCents(t) {
  return splitParts(t)
    .filter((p) => p && p.destination === 'tzedaka')
    .reduce((s, p) => s + Math.max(0, Math.floor(p.amount_cents ?? 0)), 0);
}
// Excluded part (owner, Dec 14, 2026): counts nowhere — not
// spending, not Tzedaka. chargeContribution reads only the
// Spending parts and charity reads only the Tzedaka parts, so an
// 'excluded' part already falls through both; this helper names
// the amount for display/reconciliation.
export function splitExcludedCents(t) {
  return splitParts(t)
    .filter((p) => p && p.destination === 'excluded')
    .reduce((s, p) => s + Math.max(0, Math.floor(p.amount_cents ?? 0)), 0);
}

// ---------------------------------------------------------------------------
// N1 + N2 shared helpers (Nov 5, 2026, owner-approved math fixes).
// Both live in this engine file — the single shared math source both
// compute-week and week-close import — so the two functions cannot
// drift apart again. CANONICAL DIRECTION: this root file is the
// canonical copy; the three deployed copies (supabase/functions/
// compute-week/engine.mjs, week-close/engine.mjs, _shared/engine.mjs)
// are synced FROM root, never the other way. test/p2-engine.test.mjs
// asserts all four files are byte-identical, so any drift fails the
// suite (P2-M1).
// ---------------------------------------------------------------------------

// N1 — OWNER RULE (Nov 23, 2026, F-1), replacing fund-first.
// A refund restores to the CLASSIFICATION of the charge it links
// to: a refund on a spending charge reduces the week's spending
// (nets against C in full); a refund on a fund charge goes back to
// the fund (nets 0 against C — the fund is credited by refund
// restoration, never by this walk). NO SPLITS: Cover with Savings
// is always the WHOLE charge, never part of it (owner, Nov 23,
// ~10:44), so a split purchase ($60 fund / $40 normal) cannot
// happen and there is no "fund portion first, normal portion
// second" split to compute. The spending portion of a purchase is
// therefore simply amount − fund_allocation for a charge, and 0
// for a fund_charge (whose whole amount was fund-covered).
// Spending/Tzedaka splits (owner, Dec 1, 2026) are a different
// axis and never reach this helper: a split purchase's refunds are
// held for review (split_refund_review_items) and, once decided,
// net like unlinked refunds in the refund's dated week — the
// compute-week / week-close walks skip split purchases here, and
// chargeContribution reads their Spending parts instead.
//   $100 spending purchase, $50 refund -> 50.
//   $100 fund purchase, $50 refund -> 0.
//   $100 spending purchase, $120 refund -> 100 (capped at the
//     purchase's spending portion; the excess is HELD, never netted).
// Callers net this amount (as a positive cents value) once per
// purchase, from the CUMULATIVE refund total for that purchase, so
// partial refunds ($30 + $30) are order-independent by construction.
// Unlinked refunds have no purchase to split against and keep
// netting in full, unchanged (capped at the week's charges by
// applyUnlinkedRefundCap).
// The old fund-first helper linkedRefundNormalPortionCents below is
// KEPT (pinned by test/math-fixes-n1-n2.test.mjs) but MOOT under
// this rule: on every reachable input (no splits) it returns
// exactly what linkedRefundSpendingPortionCents returns. Do not
// use it for new code; the compute-week and week-close walks use
// the classification helper. Shared fixture for the list side
// (Swift WeekTransactionsNetting must compute the same total):
// supabase/tests/f1-owner-refund-rule.test.mjs.
export function linkedRefundSpendingPortionCents(purchaseKind, purchaseAmountCents, fundAllocationCents, totalRefundedCents, isEventFund = false) {
  // Event funds (owner, Nov 28, 2026 — core): a refund on a purchase
  // tagged to an event fund nets 0 against weekly spending — the
  // purchase never counted toward the week, so its refund cannot
  // reduce the week either (it goes back to the fund).
  if (isEventFund) return 0;
  const amount = Math.max(0, Math.floor(purchaseAmountCents ?? 0));
  const fund = Math.min(Math.max(0, Math.floor(fundAllocationCents ?? 0)), amount);
  const refunded = Math.max(0, Math.floor(totalRefundedCents ?? 0));
  // A fund_charge was covered wholly by the fund: its refund goes
  // back to the fund, nothing nets against spending. A charge nets
  // its spending portion (amount − fund allocation).
  const spendingPortion = purchaseKind === 'fund_charge' ? 0 : amount - fund;
  return Math.min(refunded, spendingPortion);
}

// N1 (Nov 5, 2026) — fund-first, counted once. MOOT under the
// owner rule above (Nov 23, 2026, F-1): no split purchase can
// exist, so on every reachable input this returns exactly what
// linkedRefundSpendingPortionCents returns. Kept for the pinned
// tests in test/math-fixes-n1-n2.test.mjs; new code must use the
// classification helper instead. The NORMAL portion of a
// linked refund total for one purchase: the refund pays the fund
// portion back first (same arithmetic as restoration.mjs
// fundCreditCents = min(refundable, fundAllocation)), and only the
// remainder nets against the week's normal charges. Capped at the
// purchase's normal portion (amount - fundAllocation): a refund
// beyond the original charge is HELD, never netted here.
//   $100 purchase ($60 fund / $40 normal), $50 refund -> 0
//   ($50 fund-first, nothing left for the normal portion).
//   $100 purchase ($60 fund / $40 normal), $70 refund -> 10.
//   $100 normal purchase, $50 refund -> 50. Fully-fund -> 0.
// Callers net this amount (as a positive cents value) once per
// purchase, from the CUMULATIVE refund total for that purchase, so
// partial refunds ($30 + $30) are order-independent by construction.
// Unlinked refunds have no purchase to split against and keep
// netting in full, unchanged.
export function linkedRefundNormalPortionCents(purchaseAmountCents, fundAllocationCents, totalRefundedCents) {
  const amount = Math.max(0, Math.floor(purchaseAmountCents ?? 0));
  const fund = Math.min(Math.max(0, Math.floor(fundAllocationCents ?? 0)), amount);
  const refunded = Math.max(0, Math.floor(totalRefundedCents ?? 0));
  const fundCredit = Math.min(refunded, fund);
  return Math.min(refunded - fundCredit, amount - fund);
}

// N2 Option A — debt entering a week. Sum of restoration debt cuts
// posted AFTER the latest close before the week and UP TO AND
// INCLUDING that week: cuts posted in or before the close's week are
// already inside its stored outgoing debt (subtracting them again
// double-counts), and cuts posted after the week belong to later
// weeks, never to this week's entering debt. This is the definition
// compute-week already used; week-close's restoration now uses the
// same window. Pass null/undefined latestCloseWeekStart when there
// is no prior close (cuts are then 0 — the caller floors debt at 0
// anyway when there is no prior close).
export function restorationDebtCutsAfterClose(entries, latestCloseWeekStart, weekStart) {
  return (entries ?? [])
    .filter((r) => (latestCloseWeekStart == null || r.week_start > latestCloseWeekStart)
      && (weekStart == null || r.week_start <= weekStart))
    .reduce((s, r) => s + (r.debt_reduction_cents ?? 0), 0);
}

// ---------------------------------------------------------------------------
// Unlinked-refund cap (P2-M5, Nov 8, 2026).
// An unlinked posted refund nets against the week's charges only up to
// the charges, and nets nothing in a locked week (the excess is exposed
// as unlinked_excess_cents, never silently dropped). This is a pure
// extraction of the inline formula in compute-week/index.ts:280-282 —
// same arithmetic, no behaviour change. The Deno functions still inline
// it (they cannot import the root file); this helper is the executable
// pin the tests assert, and the TS text is regex-pinned to the same
// formula (see test/p2-engine.test.mjs). Inputs are floored at 0, as
// the callers only ever pass absolute refund totals and floored
// charges, so for every reachable input this matches the TS exactly.
export function applyUnlinkedRefundCap(unlinkedRefundAbsCents, chargesNetCents, weekLocked) {
  const abs = Math.max(0, Math.floor(unlinkedRefundAbsCents ?? 0));
  const charges = Math.max(0, Math.floor(chargesNetCents ?? 0));
  const nettedCents = weekLocked ? 0 : Math.min(abs, charges);
  return {
    nettedCents,
    excessCents: abs - nettedCents,
    chargesAfterCents: charges - nettedCents,
  };
}

// ---------------------------------------------------------------------------
// Week helpers — America/New_York, Sunday 00:00 to next Sunday 00:00.
// Dates are handled as NY calendar dates (YYYY-MM-DD strings) so DST never
// shifts a purchase into the wrong week.
// ---------------------------------------------------------------------------

// NY calendar parts for a Date (defaults to now).
export function nyParts(date = new Date()) {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: 'America/New_York',
    year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(date);
  const get = (t) => parts.find((p) => p.type === t).value;
  return { year: Number(get('year')), month: Number(get('month')), day: Number(get('day')) };
}

export function nyTodayString(date = new Date()) {
  const { year, month, day } = nyParts(date);
  return `${year}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
}

// Weekday (0=Sunday..6=Saturday) for a YYYY-MM-DD calendar date.
export function weekdayOf(dateStr) {
  const [y, m, d] = dateStr.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay();
}

// Sunday (YYYY-MM-DD) that starts the week containing dateStr.
export function weekStartOf(dateStr) {
  const [y, m, d] = dateStr.split('-').map(Number);
  const utc = new Date(Date.UTC(y, m - 1, d));
  utc.setUTCDate(utc.getUTCDate() - utc.getUTCDay());
  return utc.toISOString().slice(0, 10);
}

// Add whole days to a YYYY-MM-DD date string.
export function addDays(dateStr, days) {
  const [y, m, d] = dateStr.split('-').map(Number);
  const utc = new Date(Date.UTC(y, m - 1, d));
  utc.setUTCDate(utc.getUTCDate() + days);
  return utc.toISOString().slice(0, 10);
}

// Phantom-surplus prevention (Dec 15, 2026): a household created
// mid-month must not earn allowance for weeks before it existed.
// Weeks starting before the creation week are ineligible (no
// surplus, no debt). The partial first week (creation after
// Sunday) prorates the base by days remaining including the
// creation day, and its unspent allowance is NOT released as
// surplus — the household did not have a full week to spend it.
// Overspend of the prorated base still carries as debt.
export function householdWeekAllowance(householdStartDate, weekStart, baseCents) {
  const firstWeek = weekStartOf(householdStartDate);
  if (weekStart < firstWeek) return { eligible: false, partial: false, baseCents: 0, surplusAllowed: false };
  if (weekStart === firstWeek && householdStartDate > weekStart) {
    const daysRemaining = 7 - weekdayOf(householdStartDate);
    return {
      eligible: true, partial: true,
      baseCents: Math.round(baseCents * daysRemaining / 7),
      surplusAllowed: false,
    };
  }
  return { eligible: true, partial: false, baseCents, surplusAllowed: true };
}

// All week starts from `fromWeekStart` through `toWeekStart`, inclusive.
export function weekStartsBetween(fromWeekStart, toWeekStart) {
  const out = [];
  let cur = fromWeekStart;
  while (cur <= toWeekStart) {
    out.push(cur);
    cur = addDays(cur, 7);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Week close / surplus release / shortfall (spec A4).
// ---------------------------------------------------------------------------

// Legacy on-time release date: a week closed on the Sunday it ends has
// its surplus pending 7 days, so release = weekStart + 14 days. Kept
// for compatibility with rows closed on time. NEW closes must use
// releaseDateFromCloseDate (actual close date + 7 days, fixing the
// late-close skip in audit P1-6).
export function surplusReleaseDate(weekStart) {
  return addDays(weekStart, 14);
}

// P1-6 fix: the 7-day pending window runs from the ACTUAL close date,
// not from the week end. A week first closed 6 weeks late therefore
// still waits 7 days before releasing.
export function releaseDateFromCloseDate(closeDateStr) {
  return addDays(closeDateStr, 7);
}

export function makeSurplusRelease(weekStart, earnedSurplusCents) {
  return {
    weekStart,
    amountCents: earnedSurplusCents,
    releaseDate: surplusReleaseDate(weekStart),
    released: false,
  };
}

// Net a release against an outstanding shortfall (spec A4 shortfall rule).
// Returns { releasedToFund, remainingShortfall }.
export function applyShortfallToRelease(releaseAmountCents, shortfallCents) {
  const applied = Math.min(releaseAmountCents, shortfallCents);
  return {
    releasedToFund: releaseAmountCents - applied,
    remainingShortfall: shortfallCents - applied,
  };
}

// R13 charity: committed per income, half-up rounded, in integer cents.
// rateBp is basis points (1000 = 10%). An override REPLACES the
// default, so the caller passes the single effective rate for that
// income — never default + override.
export function charityCommittedCents(amountCents, rateBp) {
  return Math.floor((amountCents * rateBp + 5000) / 10000);
}

// A late charge reduces already-released surplus: fund goes to at most zero,
// any remainder becomes a shortfall (never a negative fund, never a clawback
// from the normal weekly budget).
// Returns { fundAvailable, shortfall }.
export function reduceFundForLateCharge(fundAvailableCents, surplusReductionCents) {
  if (surplusReductionCents <= fundAvailableCents) {
    return { fundAvailable: fundAvailableCents - surplusReductionCents, shortfall: 0 };
  }
  return {
    fundAvailable: 0,
    shortfall: surplusReductionCents - fundAvailableCents,
  };
}

// Open window: a week stays open for 28 days after it ends (weekEnd =
// weekStart + 7 days). A charge dated in a week whose end is more than 28
// days before the current week start is LOCKED: it keeps its true date but
// posts as an adjustment in the current week and locked history never changes.
export function weekLockDate(weekStart) {
  return addDays(addDays(weekStart, 7), 28);
}

export function isWeekLocked(weekStart, currentWeekStart) {
  return currentWeekStart > weekLockDate(weekStart);
}

// Late charges for locked weeks (Dec 14, 2026 — fake-debt fix).
// A charge is "late" only when it ARRIVED too late to be in its
// week's stored close: dated in a locked week that already has a
// close row, and created after that close's last recompute
// (week_closes.updated_at, stamped on every recompute upsert;
// created_at fallback for rows written before the column). The
// old rule summed EVERY charge dated in a locked closed week, so
// the day the Nov 1 week locked (Dec 13, 2026) its whole charge
// total ($4,321.13, none of it late) was re-added as a late
// adjustment and live debt inflated $360.92 -> $4,682.05. Charges
// that existed at the last recompute are already inside the
// stored close and must never post again; a backdated charge
// created after the lock (hence after the last recompute, since
// locked weeks are never recomputed) posts exactly once via the
// callers' total-minus-stored rule. When the close carries no
// usable timestamp, fall back to the lock date itself. Known
// limit: transactions have no updated_at, so an amount correction
// or reclassification of a pre-lock charge after the lock is not
// captured here (created_at does not move).
export function lockedLateChargesTotal(txns, closes, currentWeekStart) {
  const closeByWeek = new Map((closes ?? []).map((c) => [c.week_start, c]));
  return (txns ?? [])
    .filter((t) => {
      if (!t?.date) return false;
      const w = weekStartOf(t.date);
      const close = closeByWeek.get(w);
      if (!close || !isWeekLocked(w, currentWeekStart)) return false;
      if (!(t.kind === 'charge' || t.kind === 'fund_charge')) return false;
      if (t.excluded === true || t.state === 'reversed' || t.event_fund_id) return false;
      const created = Date.parse(t.created_at ?? '');
      if (!Number.isFinite(created)) return false;
      const cutoff = Date.parse(close.updated_at ?? close.created_at ?? '');
      if (Number.isFinite(cutoff)) return created > cutoff;
      return created > Date.parse(`${weekLockDate(w)}T00:00:00Z`);
    })
    .reduce((s, t) => s + chargeContribution(t), 0);
}

// Surplus notice noise guard (Dec 14, 2026): a release of $0 that
// also covered $0 of shortfall moved no money and must not write
// a surplus_notices row (live banner: "Your $0.00 surplus ...
// covered the Extra Spending shortfall."). Any nonzero surplus
// still writes its notice, including one that fully covered a
// shortfall and reached no destination.
export function shouldWriteSurplusNotice(surplusCents, shortfallAppliedCents) {
  return (surplusCents ?? 0) > 0 || (shortfallAppliedCents ?? 0) > 0;
}

export function formatCents(cents) {
  const sign = cents < 0 ? '-' : '';
  const abs = Math.abs(cents);
  const dollars = Math.floor(abs / 100).toLocaleString('en-US');
  return `${sign}$${dollars}.${String(abs % 100).padStart(2, '0')}`;
}
