// Household Budget engine + restoration tests — run with:
//   node --test test/engine.test.mjs
// All amounts are integer cents. $1 = 100.
// Spec: Household Budget — Revised iOS Spec (v2) FINAL, A2/A3/A4.
// The old refund-credit fixtures were DELETED (not kept passing):
// under FINAL there is no refund-credit model, so those tests are
// failing spec tests, not passing ones. The deferred refund question
// is MOOT and has no test here. Restoration cases below are the
// FINAL A4 acceptance cases, verbatim in amounts.

import test from 'node:test';
import assert from 'node:assert/strict';
import {
  computeWeek,
  debtRulePayment,
  debtPaymentsAfterClose,
  weekStartOf,
  addDays,
  surplusReleaseDate,
  releaseDateFromCloseDate,
  applyShortfallToRelease,
  reduceFundForLateCharge,
  isWeekLocked,
  isExcludedFromMath,
  isPendingRefund,
  pendingRefundExcludedCents,
  chargeContribution,
  lockedLateChargesTotal,
  shouldWriteSurplusNotice,
  householdWeekAllowance,
} from '../engine.mjs';
import {
  simulateWeeks,
  computeRestorationTotal,
  computeIncrementalRestoration,
  postedRefundTotalCents,
} from '../restoration.mjs';

const B = 37500; // $375 base allowance

// --- A3 worked examples (kept, all still pass under FINAL) ---------------

test('spend $400 week 1 -> debt $25, week 2 available $350', () => {
  const w1 = computeWeek({ B, C: 40000 });
  assert.equal(w1.outgoingDebt, 2500);
  assert.equal(w1.earnedSurplus, 0);
  const w2 = computeWeek({ B, D: w1.outgoingDebt, C: 0 });
  assert.equal(w2.baseAvailable, 35000);
  assert.equal(w2.available, 35000);
});

test('spend $800 week 1 -> week 1 debt $425, week 2 carried debt $50, base available $0, week 3 debt $50 absorbed, surplus $325', () => {
  const w1 = computeWeek({ B, C: 80000 });
  assert.equal(w1.outgoingDebt, 42500);
  const w2 = computeWeek({ B, D: w1.outgoingDebt, C: 0 });
  assert.equal(w2.carriedDebt, 5000);
  assert.equal(w2.baseAvailable, 0);
  assert.equal(w2.outgoingDebt, 5000);
  const w3 = computeWeek({ B, D: w2.outgoingDebt, C: 0 });
  assert.equal(w3.baseAvailable, 32500);
  assert.equal(w3.earnedSurplus, 32500);
  assert.equal(w3.outgoingDebt, 0);
});

test('spend $300 -> surplus $75', () => {
  const w = computeWeek({ B, C: 30000 });
  assert.equal(w.earnedSurplus, 7500);
  assert.equal(w.outgoingDebt, 0);
});

test('$100 temp increment + spend $300 -> surplus $75 only (unused temp earns nothing)', () => {
  const w = computeWeek({ B, T: 10000, C: 30000 });
  assert.equal(w.earnedSurplus, 7500);
  assert.equal(w.coveredTemp, 0);
  // Dashboard available follows the FINAL formula base_available + T - C,
  // which includes unused T even though surplus does not.
  assert.equal(w.available, 17500);
});

test('$100 temp + spend $450 -> no debt, surplus $0, $25 increment unused', () => {
  const w = computeWeek({ B, T: 10000, C: 45000 });
  assert.equal(w.coveredBase, 37500);
  assert.equal(w.coveredTemp, 7500);
  assert.equal(w.outgoingDebt, 0);
  assert.equal(w.earnedSurplus, 0);
  assert.equal(w.available, 2500);
});

test('incoming debt $50 + $100 temp + spend $450 -> new debt $25', () => {
  const w = computeWeek({ B, T: 10000, D: 5000, C: 45000 });
  assert.equal(w.baseAvailable, 32500);
  assert.equal(w.coveredBase, 32500);
  assert.equal(w.coveredTemp, 10000);
  assert.equal(w.newDebt, 2500);
  assert.equal(w.outgoingDebt, 2500);
});

// --- Fund returns to Spending (Dec 6, 2026, owner decision) ---------
// Take Money Out of Extra Spending offers Spending as a destination:
// the money comes back into the week's allowance as R. R covers
// charges AFTER base and BEFORE temp — and unlike temp, its UNUSED
// portion DOES become surplus (a return is real money back in the
// week, not a temporary grant, so it must never be lost at close).
// P is computed from the ORIGINAL B and is unaffected by R: a
// return never pays the incoming debt down (that is the separate
// pay_debt_from_fund path, which reduces D itself).

test('fund return $100 + no spending -> available $475, surplus $475 (unspent return earns surplus, unlike temp)', () => {
  const w = computeWeek({ B, T: 0, R: 10000, C: 0 });
  assert.equal(w.R, 10000);
  assert.equal(w.coveredReturn, 0);
  assert.equal(w.available, 47500);
  assert.equal(w.earnedSurplus, 47500);
  assert.equal(w.outgoingDebt, 0);
  // No R passed is the old behaviour — R defaults to 0.
  const plain = computeWeek({ B, C: 30000 });
  assert.equal(plain.R, 0);
  assert.equal(plain.available, 7500);
  assert.equal(plain.earnedSurplus, 7500);
});

test('fund return covers charges after base, before temp: $100 return + $100 temp + spend $475 -> temp untouched', () => {
  const w = computeWeek({ B, T: 10000, R: 10000, C: 47500 });
  assert.equal(w.coveredBase, 37500);
  assert.equal(w.coveredReturn, 10000);
  assert.equal(w.coveredTemp, 0);
  assert.equal(w.newDebt, 0);
  assert.equal(w.outgoingDebt, 0);
  assert.equal(w.earnedSurplus, 0);
  assert.equal(w.available, 10000);
});

test('fund return + temp split the over-base charges: $50 return + $100 temp + spend $500 -> $75 temp covers the rest', () => {
  const w = computeWeek({ B, T: 10000, R: 5000, C: 50000 });
  assert.equal(w.coveredBase, 37500);
  assert.equal(w.coveredReturn, 5000);
  assert.equal(w.overReturn, 7500);
  assert.equal(w.coveredTemp, 7500);
  assert.equal(w.newDebt, 0);
  assert.equal(w.available, 2500);
  assert.equal(w.earnedSurplus, 0);
});

test('fund return + temp + overspend beyond both -> new debt is only the remainder', () => {
  const w = computeWeek({ B, T: 10000, R: 5000, C: 60000 });
  assert.equal(w.coveredReturn, 5000);
  assert.equal(w.coveredTemp, 10000);
  assert.equal(w.newDebt, 7500);
  assert.equal(w.outgoingDebt, 7500);
  assert.equal(w.available, -7500);
  assert.equal(w.earnedSurplus, 0);
});

test('fund return does NOT reduce the debt or the ALL payment (live Dec 6 shape: B $400, D $261.45 ALL, R $40)', () => {
  const w = computeWeek({ B: 40000, D: 26145, C: 0, P: 26145, R: 4000, uncappedDebtPayment: true });
  assert.equal(w.debtPayment, 26145);
  assert.equal(w.baseAvailable, 13855);
  assert.equal(w.R, 4000);
  // Available rises by exactly the return: $138.55 -> $178.55
  // (before the $75 set-aside deduction, which compute-week
  // applies on top and the return never reduces).
  assert.equal(w.available, 17855);
  assert.equal(w.outgoingDebt, 0);
  assert.equal(w.earnedSurplus, 17855);
  // Same week without the return: $138.55 — the $40 difference
  // is the return alone, and the debt payment is identical.
  const noReturn = computeWeek({ B: 40000, D: 26145, C: 0, P: 26145, uncappedDebtPayment: true });
  assert.equal(noReturn.debtPayment, 26145);
  assert.equal(noReturn.available, 13855);
});

test('restoration with a fund return: a refund that frees the return restores SURPLUS, not a debt cut', () => {
  // Purchase week: $475 charges, $100 return covering $100 of
  // them, no debt. A $150 refund drops charges to $325, so the
  // return covers nothing and its full $100 becomes surplus on
  // top of the $50 unspent base — $150 restored as surplus, $0
  // debt cut. (Without R in the simulation this would misread as
  // $50 surplus + $100 debt cut, and the fund would lose $100.)
  const weeks = [
    { week_start: '2026-10-04', B, T: 0, R: 10000, charges_cents: 47500 },
    { week_start: '2026-10-11', B, T: 0, charges_cents: 0 },
  ];
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 15000,
  });
  assert.equal(total.restoredSurplusCents, 15000);
  assert.equal(total.debtReductionCents, 0);
});

test('legacy credit fields sent by a stale caller are ignored, never computed', () => {
  const plain = computeWeek({ B, T: 10000, D: 5000, C: 45000 });
  const stale = computeWeek({ B, T: 10000, D: 5000, C: 45000, R_in: 99999, X: 99999 });
  assert.deepEqual(stale, plain);
  assert.equal('outgoingCredit' in stale, false);
  assert.equal('coveredCredit' in stale, false);
});

// --- Carried Debt fund (build 29, Nov 15, 2026) -------------------------
//
// The base allowance pays at most P toward the incoming debt; the
// rest carries on. P defaults to D (the old behaviour), so every
// test above is unchanged. The real household today: B $400,
// D $3,485.46 — old model: baseAvailable $0; 25% rule: $300.

test('debt rule: 25% of a $400 base pays $100, week starts at $300', () => {
  const rule = debtRulePayment({ mode: 'percent', percentBp: 2500 }, 40000);
  assert.equal(rule, 10000);
  const w = computeWeek({ B: 40000, D: 348546, C: 0, P: rule });
  assert.equal(w.debtPayment, 10000);
  assert.equal(w.baseAvailable, 30000);
  assert.equal(w.carriedDebt, 338546);
  assert.equal(w.outgoingDebt, 338546);
  assert.equal(w.earnedSurplus, 30000);
  assert.equal(w.available, 30000);
});

test('debt rule: no P passed is the old behaviour — base absorbs the whole debt', () => {
  const w = computeWeek({ B: 40000, D: 348546, C: 0 });
  assert.equal(w.debtPayment, 40000);
  assert.equal(w.baseAvailable, 0);
  assert.equal(w.carriedDebt, 308546);
  assert.equal(w.outgoingDebt, 308546);
});

test('debt rule: fixed $50 pays $50; off pays $0 and the week keeps the full base', () => {
  const fixed = computeWeek({ B: 40000, D: 348546, C: 0, P: debtRulePayment({ mode: 'fixed', fixedCents: 5000 }, 40000) });
  assert.equal(fixed.debtPayment, 5000);
  assert.equal(fixed.baseAvailable, 35000);
  const off = computeWeek({ B: 40000, D: 348546, C: 0, P: debtRulePayment({ mode: 'off' }, 40000) });
  assert.equal(off.debtPayment, 0);
  assert.equal(off.baseAvailable, 40000);
  assert.equal(off.carriedDebt, 348546);
});

test('debt rule: payment never exceeds the debt or the base', () => {
  // Fixed $500 rule on a $400 base: the base is the only money, so
  // at most $400 is paid even though the rule says $500.
  const overBase = computeWeek({ B: 40000, D: 348546, C: 0, P: 50000 });
  assert.equal(overBase.debtPayment, 40000);
  assert.equal(overBase.baseAvailable, 0);
  assert.equal(overBase.carriedDebt, 308546);
  // Small debt: the payment stops at the debt, the week keeps the rest.
  const smallDebt = computeWeek({ B: 40000, D: 3000, C: 0, P: 10000 });
  assert.equal(smallDebt.debtPayment, 3000);
  assert.equal(smallDebt.baseAvailable, 37000);
  assert.equal(smallDebt.carriedDebt, 0);
  assert.equal(smallDebt.outgoingDebt, 0);
});

test('debtRulePayment: percent floors, 0% and null rule pay nothing, 100% pays the base', () => {
  assert.equal(debtRulePayment({ mode: 'percent', percentBp: 2500 }, 40000), 10000);
  assert.equal(debtRulePayment({ mode: 'percent', percentBp: 3333 }, 40000), 13332);
  assert.equal(debtRulePayment({ mode: 'percent', percentBp: 0 }, 40000), 0);
  assert.equal(debtRulePayment(null, 40000), 0);
  assert.equal(debtRulePayment({ mode: 'percent', percentBp: 10000 }, 40000), 40000);
  assert.equal(debtRulePayment({ mode: 'fixed', fixedCents: 5000 }, 40000), 5000);
});

test('debtPaymentsAfterClose: extra_fund/clear/allowance in the window count; surplus never does', () => {
  const payments = [
    { week_start: '2026-11-08', amount_cents: 10000, source: 'extra_fund' },
    { week_start: '2026-11-15', amount_cents: 5000, source: 'clear' },
    { week_start: '2026-11-15', amount_cents: 2000, source: 'allowance' },
    { week_start: '2026-11-15', amount_cents: 7000, source: 'surplus' },
    { week_start: '2026-11-01', amount_cents: 9000, source: 'extra_fund' },
    { week_start: '2026-11-22', amount_cents: 3000, source: 'extra_fund' },
  ];
  // Latest close week Nov 8, requested week Nov 15: the Nov 8 payment
  // is inside the close, the Nov 1 payment is before it, the Nov 22
  // payment is after the requested week, the surplus payment is
  // already inside the close that recorded it. Only clear + allowance count.
  assert.equal(debtPaymentsAfterClose(payments, '2026-11-08', '2026-11-15'), 7000);
  assert.equal(debtPaymentsAfterClose(payments, null, '2026-11-15'), 26000);
});

test('restoration simulation with a 25% rule: the week\'s $300 surplus pays the debt first, the fund gets $0', () => {
  const rule = { mode: 'percent', percentBp: 2500 };
  const sim = simulateWeeks(
    [{ week_start: '2026-11-15', B: 40000, T: 0, charges_cents: 0 }], 348546, rule);
  assert.equal(sim.perWeek[0].debtPayment, 10000);
  assert.equal(sim.perWeek[0].earnedSurplus, 30000);
  assert.equal(sim.totalSurplus, 0);
  assert.equal(sim.outgoingDebt, 308546);
  // Same week, no rule: the old behaviour — the base absorbs the
  // whole debt, the week earns nothing, the same debt carries out.
  const old = simulateWeeks(
    [{ week_start: '2026-11-15', B: 40000, T: 0, charges_cents: 0 }], 348546);
  assert.equal(old.perWeek[0].debtPayment, 40000);
  assert.equal(old.perWeek[0].earnedSurplus, 0);
  assert.equal(old.totalSurplus, 0);
  assert.equal(old.outgoingDebt, 308546);
});

test('restoration simulation: a small debt is paid off and the surplus remains', () => {
  const sim = simulateWeeks(
    [{ week_start: '2026-11-15', B: 40000, T: 0, charges_cents: 0 }], 5000,
    { mode: 'percent', percentBp: 2500 });
  assert.equal(sim.perWeek[0].debtPayment, 5000);
  assert.equal(sim.totalSurplus, 35000);
  assert.equal(sim.outgoingDebt, 0);
});

test('restoration simulation: a stored per-week payment wins over the rule', () => {
  const sim = simulateWeeks(
    [{ week_start: '2026-11-15', B: 40000, T: 0, charges_cents: 0, debtPaymentCents: 20000 }],
    348546, { mode: 'percent', percentBp: 2500 });
  assert.equal(sim.perWeek[0].debtPayment, 20000);
  assert.equal(sim.totalSurplus, 0);
  assert.equal(sim.outgoingDebt, 308546);
});

test('restoration total with a 25% rule: a $100 refund restores $100 of surplus, no debt cut', () => {
  const weeks = [
    { week_start: '2026-11-01', B: 37500, T: 0, charges_cents: 40000 },
    { week_start: '2026-11-08', B: 37500, T: 0, charges_cents: 0 },
  ];
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-11-01',
    purchaseAmountCents: 40000, fundAllocationCents: 0,
    totalRefundedCents: 10000, initialDebtCents: 20000,
    debtRule: { mode: 'percent', percentBp: 2500 },
  });
  assert.equal(total.baseline.totalSurplus, 15000);
  assert.equal(total.reduced.totalSurplus, 25000);
  assert.equal(total.restoredSurplusCents, 10000);
  assert.equal(total.debtReductionCents, 0);
});

test('$75 released / $60 fund spend / $50 late reduction -> fund $0, shortfall $35', () => {
  const afterSpend = 7500 - 6000; // $15 left in the fund
  const res = reduceFundForLateCharge(afterSpend, 5000);
  assert.equal(res.fundAvailable, 0);
  assert.equal(res.shortfall, 3500);
  // Next release is netted against the shortfall before it becomes spendable.
  const next = applyShortfallToRelease(5000, res.shortfall);
  assert.equal(next.releasedToFund, 1500);
  assert.equal(next.remainingShortfall, 0);
});

test('surplus release: pending 7 days after close, released exactly once (release date = week start + 14 days on time)', () => {
  assert.equal(surplusReleaseDate('2026-10-25'), '2026-11-08');
  const releaseDate = surplusReleaseDate('2026-10-25');
  assert.equal('2026-11-01' < releaseDate, true);
  assert.equal('2026-11-08' >= releaseDate, true);
});

test('P1-6: pending window anchors to the ACTUAL close date (close + 7 days), not the week end', () => {
  // A week starting 2026-09-20 closed late on 2026-11-01 releases 2026-11-08,
  // not on the on-time date (week start + 14 = 2026-10-04, long past).
  assert.equal(releaseDateFromCloseDate('2026-11-01'), '2026-11-08');
  assert.equal(releaseDateFromCloseDate('2026-10-25'), '2026-11-01');
});

test('28-day open window: recent weeks open, old weeks locked; locked adjustments post to current week', () => {
  assert.equal(isWeekLocked('2026-09-20', '2026-11-01'), true);
  assert.equal(isWeekLocked('2026-10-25', '2026-11-01'), false);
});

test('week boundaries: Saturday belongs to the closing week, Sunday starts a new week', () => {
  assert.equal(weekStartOf('2026-10-31'), '2026-10-25'); // Saturday
  assert.equal(weekStartOf('2026-11-01'), '2026-11-01'); // Sunday
  assert.equal(addDays('2026-10-25', 7), '2026-11-01');
});

// --- Transaction counting rules (P0-12, A7) -------------------------------

// F-1 (owner rule, Nov 23, 2026 — supersedes the old P0-12 rule this
// test used to pin): a PENDING/provisional refund counts RIGHT AWAY,
// exactly like a pending charge. The deployed engine has carried
// this rule since Nov 23; the root copy was stale (pre-F-1) until
// the Dec 1, 2026 split work re-synced it, which is what flipped
// this test. pendingRefundExcludedCents keeps its arithmetic — the
// name is legacy; the sum is the pending-refund cents that ARE
// counted, reported for display.
test('counting rules: provisional refunds count right away (F-1), provisional charges count, payment/cashback/reversed/excluded never count', () => {
  const charge = { amount_cents: 4000, kind: 'charge', state: 'verified', excluded: false, fund_allocation_cents: 0 };
  const provCharge = { ...charge, state: 'provisional' };
  const provRefund = { amount_cents: -15000, kind: 'refund', state: 'provisional', excluded: false };
  const postedRefund = { ...provRefund, state: 'verified' };
  const payment = { amount_cents: -50000, kind: 'payment', state: 'verified', excluded: false };
  const cashback = { amount_cents: -2500, kind: 'cashback', state: 'verified', excluded: false };
  const reversed = { ...charge, state: 'reversed' };
  const excluded = { ...charge, excluded: true };
  assert.equal(isExcludedFromMath(provRefund), false);
  assert.equal(isExcludedFromMath(provCharge), false);
  assert.equal(isExcludedFromMath(postedRefund), false);
  assert.equal(isExcludedFromMath(payment), true);
  assert.equal(isExcludedFromMath(cashback), true);
  assert.equal(isExcludedFromMath(reversed), true);
  assert.equal(isExcludedFromMath(excluded), true);
  assert.equal(isPendingRefund(provRefund), true);
  assert.equal(isPendingRefund(postedRefund), false);
  assert.equal(pendingRefundExcludedCents([provRefund, postedRefund, charge]), 15000);
  assert.equal(chargeContribution(charge), 4000);
  assert.equal(chargeContribution({ ...charge, fund_allocation_cents: 1000 }), 3000);
  assert.equal(chargeContribution(provRefund), 0);
  assert.equal(chargeContribution(payment), 0);
});

// --- Restoration helpers --------------------------------------------------

function weeksFromCharges(chargesByWeekStart, extra = {}) {
  // chargesByWeekStart: { 'YYYY-MM-DD': charges_cents } in week order.
  return Object.entries(chargesByWeekStart).map(([week_start, charges_cents]) => ({
    week_start, B, T: extra[week_start]?.T ?? 0, charges_cents,
  }));
}

test('FINAL A4: $475 purchase wk1 + $150 refund wk8, wk2 empty -> $150 surplus, $0 debt cut', () => {
  // Horizon = purchase week through the last COMPLETED week (wk7 here;
  // wk8 is the in-progress current week and is never simulated).
  const weeks = weeksFromCharges({
    '2026-10-04': 47500, '2026-10-11': 0, '2026-10-18': 0, '2026-10-25': 0,
    '2026-11-01': 0, '2026-11-08': 0, '2026-11-15': 0,
  });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 15000,
  });
  assert.equal(total.restoredSurplusCents, 15000);
  assert.equal(total.debtReductionCents, 0);
  assert.equal(total.heldCents, 0);
});

test('FINAL A4 variant: same purchase, debt still outstanding -> $50 surplus + $100 debt cut', () => {
  // Weeks 2-7 each spend the full $375, so the $100 debt is never
  // absorbed and is still outstanding at the end of the last
  // completed week (wk7). The in-progress wk8 is excluded from the
  // horizon: including an empty wk8 would absorb the debt in the
  // baseline run and change this case to $150 surplus / $0 debt cut.
  const weeks = weeksFromCharges({
    '2026-10-04': 47500, '2026-10-11': 37500, '2026-10-18': 37500, '2026-10-25': 37500,
    '2026-11-01': 37500, '2026-11-08': 37500, '2026-11-15': 37500,
  });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 15000,
  });
  assert.equal(total.restoredSurplusCents, 5000);
  assert.equal(total.debtReductionCents, 10000);
});

test('FINAL A4: $300 purchase, full $300 refund -> $300 restored', () => {
  const weeks = weeksFromCharges({ '2026-10-04': 30000, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 30000,
    totalRefundedCents: 30000,
  });
  assert.equal(total.restoredSurplusCents, 30000);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4: $475 purchase with $100 temp, $100 refund -> $0 (temp-covered portion restores nothing)', () => {
  const weeks = [
    { week_start: '2026-10-04', B, T: 10000, charges_cents: 47500 },
    { week_start: '2026-10-11', B, T: 0, charges_cents: 0 },
  ];
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 10000,
  });
  assert.equal(total.restoredSurplusCents, 0);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4: $475 purchase with $100 temp, $150 refund -> $50 (only the amount above temp restores)', () => {
  const weeks = [
    { week_start: '2026-10-04', B, T: 10000, charges_cents: 47500 },
    { week_start: '2026-10-11', B, T: 0, charges_cents: 0 },
  ];
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 15000,
  });
  assert.equal(total.restoredSurplusCents, 5000);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4: $60 fund purchase, $60 refund -> fund +$60, surplus unchanged', () => {
  // A fully fund-paid purchase contributes $0 to normal charges.
  const weeks = weeksFromCharges({ '2026-10-04': 0, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 6000,
    fundAllocationCents: 6000, totalRefundedCents: 6000,
  });
  assert.equal(total.fundCreditCents, 6000);
  assert.equal(total.restoredSurplusCents, 0);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4 + shortfall: $35 shortfall + $50 restoration -> $35 offsets shortfall, $15 spendable', () => {
  // $425 wk1 purchase (debt $50), wk2 empty; $50 refund restores $50.
  const weeks = weeksFromCharges({ '2026-10-04': 42500, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 42500,
    totalRefundedCents: 5000,
  });
  assert.equal(total.restoredSurplusCents, 5000);
  const applied = applyShortfallToRelease(total.restoredSurplusCents, 3500);
  assert.equal(applied.releasedToFund, 1500);
  assert.equal(applied.remainingShortfall, 0);
});

test('FINAL A4: $500 refund vs $475 purchase -> $475 restores, $25 held, held restores nothing', () => {
  const weeks = weeksFromCharges({ '2026-10-04': 47500, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 50000,
  });
  assert.equal(total.heldCents, 2500);
  assert.equal(total.refundableCents, 47500);
  assert.equal(total.restoredSurplusCents, 47500);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4: partial refunds $100 then $200 total exactly a single $300 refund, never more', () => {
  const weeks = weeksFromCharges({ '2026-10-04': 30000, '2026-10-11': 0 });
  const args = (n) => ({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 30000, totalRefundedCents: n,
  });
  const single = computeRestorationTotal(args(30000));
  const first = computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(0)),
    newTotal: computeRestorationTotal(args(10000)), newRefundCents: 10000,
  });
  const second = computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(10000)),
    newTotal: computeRestorationTotal(args(30000)), newRefundCents: 20000,
  });
  assert.equal(first.restoredSurplusCents, 10000);
  assert.equal(first.restoredSurplusCents <= 10000, true);
  assert.equal(second.restoredSurplusCents, 20000);
  assert.equal(second.restoredSurplusCents <= 20000, true);
  assert.equal(first.restoredSurplusCents + second.restoredSurplusCents, single.restoredSurplusCents);
});

test('FINAL A4: partial-refund order independence ($200 then $100 == $100 then $200)', () => {
  const weeks = weeksFromCharges({ '2026-10-04': 30000, '2026-10-11': 0 });
  const args = (n) => ({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 30000, totalRefundedCents: n,
  });
  const orderA = computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(0)),
    newTotal: computeRestorationTotal(args(10000)), newRefundCents: 10000,
  }).restoredSurplusCents + computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(10000)),
    newTotal: computeRestorationTotal(args(30000)), newRefundCents: 20000,
  }).restoredSurplusCents;
  const orderB = computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(0)),
    newTotal: computeRestorationTotal(args(20000)), newRefundCents: 20000,
  }).restoredSurplusCents + computeIncrementalRestoration({
    priorTotal: computeRestorationTotal(args(20000)),
    newTotal: computeRestorationTotal(args(30000)), newRefundCents: 10000,
  }).restoredSurplusCents;
  assert.equal(orderA, 30000);
  assert.equal(orderB, 30000);
  assert.equal(orderA, orderB);
});

test('FINAL A4: pending refund restores nothing; posted-only totals', () => {
  const pendingOnly = [{ amount_cents: -15000, kind: 'refund', state: 'provisional', excluded: false }];
  const posted = [{ amount_cents: -15000, kind: 'refund', state: 'verified', excluded: false }];
  assert.equal(postedRefundTotalCents(pendingOnly), 0);
  assert.equal(postedRefundTotalCents(posted), 15000);
  // A pending refund contributes a $0 cumulative total, i.e. no restoration.
  const weeks = weeksFromCharges({ '2026-10-04': 47500, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: postedRefundTotalCents(pendingOnly),
  });
  assert.equal(total.restoredSurplusCents, 0);
  assert.equal(total.debtReductionCents, 0);
});

test('FINAL A4: pending refund later removed leaves no trace (same as never existed)', () => {
  const weeks = weeksFromCharges({ '2026-10-04': 47500, '2026-10-11': 0 });
  const neverExisted = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: postedRefundTotalCents([]),
  });
  const pendingThenRemoved = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: postedRefundTotalCents([
      { amount_cents: -15000, kind: 'refund', state: 'provisional', excluded: false },
    ]),
  });
  assert.deepEqual(pendingThenRemoved, neverExisted);
});

test('FINAL A4: replay idempotency + read-only simulation (inputs and stored state identical after re-run)', () => {
  const weeks = weeksFromCharges({
    '2026-10-04': 47500, '2026-10-11': 37500, '2026-10-18': 0,
  });
  const before = structuredClone(weeks);
  const args = {
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 47500,
    totalRefundedCents: 15000,
  };
  const first = computeRestorationTotal(args);
  const second = computeRestorationTotal(args);
  assert.deepEqual(second, first);
  assert.deepEqual(weeks, before); // inputs not mutated
  const simA = simulateWeeks(weeks, 0);
  const simB = simulateWeeks(weeks, 0);
  assert.deepEqual(simB, simA);
  assert.deepEqual(weeks, before); // simulation is read-only
});

test('FINAL A4: split fund purchase uses fund-first ordering (owner-confirmed Nov 5, 2026 — N1 Option A; P2-M3)', () => {
  // $100 purchase: $60 fund + $40 normal. Normal charges in wk1 = $40.
  // $80 refund -> $60 fund credit + $20 normal restoration.
  const weeks = weeksFromCharges({ '2026-10-04': 4000, '2026-10-11': 0 });
  const total = computeRestorationTotal({
    weeks, purchaseWeekStart: '2026-10-04', purchaseAmountCents: 10000,
    fundAllocationCents: 6000, totalRefundedCents: 8000,
  });
  assert.equal(total.fundCreditCents, 6000);
  assert.equal(total.restoredSurplusCents, 2000);
  assert.equal(total.fundCreditCents + total.restoredSurplusCents, 8000);
});

// --- Fake-debt late adjustment (Dec 14, 2026) ----------------------------
// Live incident: the Nov 1 week locked on Dec 13 and its WHOLE charge
// total ($4,321.13, none late) was re-added as a late adjustment,
// inflating debt $360.92 -> $4,682.05. Only charges that arrived after
// the locked week's close was last recomputed may post as late.
test('lockedLateChargesTotal: locking a week with existing charges posts $0 late', () => {
  const closes = [{ week_start: '2026-11-01', late_adjustment_cents: 0, created_at: '2026-11-08T05:59:10Z', updated_at: '2026-12-13T03:54:23Z' }];
  const txns = [
    { date: '2026-11-02', amount_cents: 200000, kind: 'charge', state: 'verified', excluded: false, created_at: '2026-11-02T12:00:00Z' },
    { date: '2026-11-05', amount_cents: 232113, kind: 'charge', state: 'verified', excluded: false, created_at: '2026-11-20T12:00:00Z' },
  ];
  // Current week Dec 13: Nov 1 week is locked, nothing arrived late.
  assert.equal(lockedLateChargesTotal(txns, closes, '2026-12-13'), 0);
  // A week later (Nov 8 week locking) still $0 for these charges.
  assert.equal(lockedLateChargesTotal(txns, closes, '2026-12-20'), 0);
});

test('lockedLateChargesTotal: backdated charge created after the lock posts only itself', () => {
  const closes = [{ week_start: '2026-11-01', late_adjustment_cents: 0, created_at: '2026-11-08T05:59:10Z', updated_at: '2026-12-13T03:54:23Z' }];
  const txns = [
    { date: '2026-11-02', amount_cents: 432113, kind: 'charge', state: 'verified', excluded: false, created_at: '2026-11-02T12:00:00Z' },
    { date: '2026-11-04', amount_cents: 2599, kind: 'charge', state: 'verified', excluded: false, created_at: '2026-12-14T15:00:00Z' },
    // Excluded / reversed / event-fund / non-charge arrivals never post.
    { date: '2026-11-04', amount_cents: 1000, kind: 'charge', state: 'verified', excluded: true, created_at: '2026-12-14T15:00:00Z' },
    { date: '2026-11-04', amount_cents: 1000, kind: 'charge', state: 'reversed', excluded: false, created_at: '2026-12-14T15:00:00Z' },
    { date: '2026-11-04', amount_cents: 1000, kind: 'charge', state: 'verified', excluded: false, event_fund_id: 'fund-1', created_at: '2026-12-14T15:00:00Z' },
    { date: '2026-11-04', amount_cents: 1000, kind: 'income', state: 'verified', excluded: false, created_at: '2026-12-14T15:00:00Z' },
  ];
  assert.equal(lockedLateChargesTotal(txns, closes, '2026-12-13'), 2599);
});

test('lockedLateChargesTotal: charge included in a pre-lock recompute never double-posts; unclosed/unlocked weeks post nothing', () => {
  // Charge arrived Dec 10 (after lock date Dec 6) but a Dec 12 recompute
  // already included it in the stored close (updated_at Dec 13 03:54Z).
  const closes = [{ week_start: '2026-11-01', late_adjustment_cents: 0, created_at: '2026-11-08T05:59:10Z', updated_at: '2026-12-13T03:54:23Z' }];
  const included = [{ date: '2026-11-03', amount_cents: 5000, kind: 'charge', state: 'verified', excluded: false, created_at: '2026-12-10T12:00:00Z' }];
  assert.equal(lockedLateChargesTotal(included, closes, '2026-12-13'), 0);
  // Same arrival, but no recompute since Nov 8: it is not in the stored
  // close, so it must post as late rather than vanish.
  const stale = [{ ...closes[0], updated_at: '2026-11-08T05:59:10Z' }];
  assert.equal(lockedLateChargesTotal(included, stale, '2026-12-13'), 5000);
  // Not yet locked (Dec 6 current week) and no close row: nothing posts.
  assert.equal(lockedLateChargesTotal(included, closes, '2026-12-06'), 0);
  assert.equal(lockedLateChargesTotal(included, [], '2026-12-13'), 0);
});

test('shouldWriteSurplusNotice: $0 surplus + $0 shortfall writes no notice; any real money does', () => {
  assert.equal(shouldWriteSurplusNotice(0, 0), false);
  assert.equal(shouldWriteSurplusNotice(27500, 0), true);
  // Surplus fully covering a shortfall (nothing reaches a destination)
  // still writes its notice.
  assert.equal(shouldWriteSurplusNotice(27500, 27500), true);
  assert.equal(shouldWriteSurplusNotice(10000, 10000), true);
});

test('householdWeekAllowance: no allowance before creation week (phantom surplus)', () => {
  // Abi case: created Thu 2026-11-26, base $6,000.
  for (const ws of ['2026-11-01', '2026-11-08', '2026-11-15']) {
    const r = householdWeekAllowance('2026-11-26', ws, 600000);
    assert.equal(r.eligible, false);
    assert.equal(r.baseCents, 0);
    assert.equal(r.surplusAllowed, false);
  }
  // Partial first week: Thu-Sat = 3/7 of base, no surplus release.
  const partial = householdWeekAllowance('2026-11-26', '2026-11-22', 600000);
  assert.equal(partial.partial, true);
  assert.equal(partial.baseCents, 257143);
  assert.equal(partial.surplusAllowed, false);
  // First full week: full base, surplus allowed.
  const full = householdWeekAllowance('2026-11-26', '2026-11-29', 600000);
  assert.deepEqual(full, { eligible: true, partial: false, baseCents: 600000, surplusAllowed: true });
  // Created on Sunday: that week is a full week.
  const sunday = householdWeekAllowance('2026-11-29', '2026-11-29', 37500);
  assert.equal(sunday.partial, false);
  assert.equal(sunday.baseCents, 37500);
  // Created Saturday: 1/7 prorated.
  assert.equal(householdWeekAllowance('2026-11-28', '2026-11-22', 70000).baseCents, 10000);
});
