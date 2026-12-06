// Set-aside "already moved" counts the credit already in the fund
// (owner, Dec 5, 2026).
//
// THE BUG (verified live, Dec 5): the Extra Spending fund already held
// the full $75 for week 2026-11-29 — a $50 manual allowance_transfer
// (Dec 2, 8:34 PM) AND a $25 set_aside ledger entry ("Weekly set-aside
// for week 2026-11-29", Dec 2, 11:45 PM, written by week-close when
// the week opened late) — but the screen read "$50.00 already moved,
// $25.00 more at the close." compute-week's "already moved"
// (allowance_to_fund_cents) summed only kind='allowance_transfer',
// and set_aside_remaining_cents was max(0, target − transfers), so
// both figures ignored the credit already in the ledger.
//
// THE FIX (three halves, all pinned here):
//   1. compute-week counts the kind='set_aside' rows for the week as
//      set_aside_credited_cents, and the remaining top-up is
//      max(0, target − transfers − credited) — $0 once the target is
//      already met. allowance_to_fund_cents stays MANUAL transfers
//      only: the app splits allowanceOutCents on it (FundsForms debt
//      vs fund split, Weekly sheet From Allowance row, WeekBreakdown),
//      and the credit never left this week's allowance — folding it
//      in would break those splits.
//   2. The Available deduction is UNCHANGED: the allowance still
//      gives up max(target, transfers) — the credit was funded from
//      the PRIOR week's surplus, so subtracting it from this week's
//      allowance would let the user spend money the fund already
//      holds. The deduction and the display remaining are genuinely
//      different quantities once a credit row exists mid-week, and
//      they must not share one variable.
//   3. transfer_allowance_to_fund reconciles the week's set_aside
//      row at transfer time (SET to max(0, target − transfers), the
//      same set-semantics as week-close's upsert): a transfer tapped
//      AFTER the week opened with a full credit would otherwise
//      stack on top of it ($75 credit + $50 manual = $125 in the
//      fund against a $75 target), and the close of THIS week
//      credits the NEXT week, so nothing would ever reconcile it
//      back. Only an EXISTING row is touched; the close owns
//      creating the row.
//   4. week-close itself needs NO change: its top-up is still
//      max(0, target − manual transfers) and upsert_set_aside_credit
//      SETS the row (never adds), so closing the week never moves
//      another $25 for a week whose credit is already in the ledger —
//      and the close of week W credits week W+1, never W again.
//      Pinned here so a later "fix" cannot turn the set into an add.
//
// The live proof is in PH2, not here: $75 target + $50 manual +
// $25 set_aside row → compute-week reads already-moved $75,
// remaining $0, Available unchanged; the week-close top-up for
// that week is $0 (no second $25, no $100 fund).

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const computeWeekTs = read('../supabase/functions/compute-week/index.ts');
const weekCloseTs = read('../supabase/functions/week-close/index.ts');
const transferSql = read('../supabase/allowance-as-source.sql');
const upsertSql = read('../supabase/fund-ledger-set-aside-unique.sql');

// The Model B display formula, pinned as arithmetic (target,
// manual transfers, credited set-aside rows) — the live case first.
const displayRemaining = (target, transfers, credited, on = true) =>
  (on ? Math.max(0, target - transfers - credited) : 0);
const alreadyMoved = (transfers, credited) => transfers + credited;

test('set-aside display: live case $75 target, $50 manual, $25 credited → $75 moved, $0 more', () => {
  assert.equal(alreadyMoved(5000, 2500), 7500);
  assert.equal(displayRemaining(7500, 5000, 2500), 0);
});

test('set-aside display: no credit yet → the old figures (regression cases)', () => {
  // $0 manual + $75 target → $0 moved, $75 more (regression §A case 1).
  assert.equal(alreadyMoved(0, 0), 0);
  assert.equal(displayRemaining(7500, 0, 0), 7500);
  // $50 manual + $75 target, no credit row → $50 moved, $25 more.
  assert.equal(alreadyMoved(5000, 0), 5000);
  assert.equal(displayRemaining(7500, 5000, 0), 2500);
  // $100 manual + $75 target → $100 moved, $0 more (case 3).
  assert.equal(alreadyMoved(10000, 0), 10000);
  assert.equal(displayRemaining(7500, 10000, 0), 0);
});

test('set-aside display: credit-first week, $50 manual after a $75 credit → $125 in the fund, $0 more', () => {
  // The fund genuinely holds $125 here until the transfer-time
  // reconcile below shrinks the credit to $25 — the display must
  // report what is in the ledger, not what the target wishes.
  assert.equal(alreadyMoved(5000, 7500), 12500);
  assert.equal(displayRemaining(7500, 5000, 7500), 0);
});

test('set-aside display: mode off → $0 remaining whatever the ledger holds', () => {
  assert.equal(displayRemaining(7500, 5000, 2500, false), 0);
});

// The Available deduction must NOT subtract the credited amount:
// the credit never left this week's allowance. Total set-aside
// deduction = max(0, target − transfers) + transfers
// = max(target, transfers) — the full target slice even when part
// of it is already credited from the prior week's surplus.
const allowanceDeduction = (target, transfers, on = true) =>
  (on ? Math.max(0, target - transfers) + transfers : transfers);
test('set-aside deduction: live case still deducts the full $75 from the allowance', () => {
  assert.equal(allowanceDeduction(7500, 5000), 7500);
  assert.equal(allowanceDeduction(7500, 10000), 10000);
  assert.equal(allowanceDeduction(7500, 0), 7500);
  assert.equal(allowanceDeduction(7500, 5000, false), 5000);
});

// --- compute-week source pins -------------------------------------------

test('compute-week reads the kind=set_aside rows for the week', () => {
  assert.match(computeWeekTs, /\.eq\('kind', 'set_aside'\)/);
  assert.match(computeWeekTs, /setAsideCreditedCents/);
  assert.match(computeWeekTs, /set_aside_credited_cents: setAsideCreditedCents/);
});

test('compute-week remaining subtracts the credited rows', () => {
  assert.match(
    computeWeekTs,
    /setAsideCents - fundTransferCents - setAsideCreditedCents/
  );
});

test('compute-week allowance deduction does NOT subtract the credited rows', () => {
  // The deduction is its own variable on the old formula — the
  // display remaining and the deduction must not share one value.
  assert.match(
    computeWeekTs,
    /setAsideDeductionCents = setAsideOn \? Math\.max\(0, setAsideCents - fundTransferCents\) : 0/
  );
  assert.match(
    computeWeekTs,
    /totalAllowanceDeductionCents = setAsideDeductionCents \+ allowanceOutCents/
  );
});

test('compute-week allowance_to_fund_cents stays manual transfers only', () => {
  assert.match(computeWeekTs, /allowance_to_fund_cents: fundTransferCents/);
});

// --- transfer-time reconcile pins ---------------------------------------

test('transfer_allowance_to_fund reconciles the existing set_aside row to max(0, target − moved)', () => {
  assert.match(
    transferSql,
    /v_new_credit := greatest\(0, coalesce\(v_target, 0\) - v_moved\)/
  );
  // SET, never add: an UPDATE to the computed amount.
  assert.match(
    transferSql,
    /update public\.fund_ledger set amount_cents = v_new_credit/
  );
  // Only an existing row is touched — the close owns creating it.
  assert.match(transferSql, /and kind = 'set_aside' and week_start = v_cur_week/);
  assert.match(transferSql, /if found and v_old_credit <> v_new_credit then/);
  // The reconcile is audited, like week-close's own adjustments.
  assert.match(transferSql, /'Weekly set-aside adjusted'/);
});

test('transfer reconcile: credit-first $75 + $50 manual → credit $25, fund $75 total', () => {
  const reconcile = (target, moved, on = true) =>
    (on ? Math.max(0, target - moved) : 0);
  assert.equal(reconcile(7500, 5000), 2500);
  assert.equal(reconcile(7500, 10000), 0);
  assert.equal(reconcile(7500, 0), 7500);
  assert.equal(reconcile(7500, 5000, false), 0);
});

// --- week-close pins: the close never adds a second credit -------------

test('week-close top-up still counts manual transfers only, and the upsert SETS the row', () => {
  // The top-up is max(0, amount − manual transfers) — the credited
  // rows are not subtracted here because the upsert below SETS the
  // row to the top-up instead of adding to it.
  assert.match(
    weekCloseTs,
    /currentTopUp = currentSetAside\.mode === 'on'\s*\n\s*\? Math\.max\(0, currentSetAside\.amount - \(fundTransferByWeek\.get\(currentWeekStart\) \?\? 0\)\)/
  );
  assert.match(
    upsertSql,
    /do update set amount_cents = excluded\.amount_cents/
  );
  // The close credits the week it OPENS (the next week), never the
  // week it closes — so closing week W cannot move another $25 for W.
  assert.match(weekCloseTs, /p_week_start: currentWeekStart/);
});
