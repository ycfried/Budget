// Fund returns to Spending (Dec 6, 2026, owner decision) —
// Take Money Out of Extra Spending offers Spending as a destination
// (the other destination reuses pay_debt_from_fund, no new code).
// Pins: the fund_returns table + return_fund_to_spending RPC in
// supabase/fund-returns.sql, the R input in the shared engine, and
// the wiring in compute-week and week-close. Run with:
//   node --test test/fund-returns.test.mjs

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { computeWeek } from '../engine.mjs';

const sql = readFileSync(new URL('../supabase/fund-returns.sql', import.meta.url), 'utf8');
const computeWeekTs = readFileSync(new URL('../supabase/functions/compute-week/index.ts', import.meta.url), 'utf8');
const weekCloseTs = readFileSync(new URL('../supabase/functions/week-close/index.ts', import.meta.url), 'utf8');

test('fund_returns table: the seven contract columns, permanent rows, positive amounts, Sunday weeks', () => {
  assert.match(sql, /create table if not exists fund_returns \(/);
  for (const col of ['household_id uuid not null', 'week_start date not null',
    'amount_cents integer not null', 'note text not null',
    'created_by uuid', 'created_at timestamptz not null']) {
    assert.ok(sql.includes(col), `fund_returns has ${col}`);
  }
  assert.match(sql, /check \(amount_cents > 0\)/);
  assert.match(sql, /check \(extract\(dow from week_start\) = 0\)/);
  // No update/delete path anywhere in the file: rows are permanent.
  assert.equal(sql.includes('update fund_returns'), false);
  assert.equal(sql.includes('delete from fund_returns'), false);
});

test('fund_returns RLS follows the temp_increases pattern: members read, RPC-only writes', () => {
  assert.match(sql, /alter table fund_returns enable row level security;/);
  assert.match(sql, /grant select on fund_returns to authenticated;/);
  assert.match(sql, /create policy "members read own fund returns"\n\s+on fund_returns for select/);
  assert.equal(sql.includes('grant insert on fund_returns'), false);
  assert.equal(sql.includes('grant update on fund_returns'), false);
});

test('return_fund_to_spending: admin-only, household lock, allocate_fund, current-week row, clear audit text', () => {
  assert.match(sql, /create or replace function public\.return_fund_to_spending\(p_household_id uuid, p_amount_cents integer, p_note text\)/);
  assert.match(sql, /returns void\nlanguage plpgsql\nsecurity definer/);
  assert.match(sql, /if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive';/);
  assert.match(sql, /role = 'admin'\) then\n\s+raise exception 'admin only';/);
  // Same per-household lock as allocate_fund (04-admin-rpcs.sql §2).
  assert.match(sql, /perform 1 from households where id = p_household_id for update;/);
  // The fund side goes through allocate_fund (balance check, ledger
  // row, its own audit) — never a hand-rolled ledger insert here.
  assert.match(sql, /perform public\.allocate_fund\(p_household_id, p_amount_cents, v_note, null\);/);
  assert.equal(sql.includes('insert into fund_ledger'), false);
  // The return row is stamped with the CURRENT week (NY Sunday),
  // never a caller-supplied week.
  assert.match(sql, /v_cur_week date := v_now - extract\(dow from v_now\)::int;/);
  assert.match(sql, /insert into fund_returns \(household_id, week_start, amount_cents, note, created_by\)\n\s+values \(p_household_id, v_cur_week, p_amount_cents, coalesce\(p_note, ''\), auth\.uid\(\)\);/);
  // Clear audit text — 'Returned from Extra Spending to Spending',
  // not allocate_fund's 'Extra Fund spending recorded'.
  assert.match(sql, /'Returned from Extra Spending to Spending'/);
  // NOT temp_increases: a return must never be labelled a
  // Temporary Increase (comments excluded — the header explains why).
  const code = sql.split('\n').filter((l) => !l.trimStart().startsWith('--')).join('\n');
  assert.equal(code.includes('temp_increases'), false);
  // The set-aside target is untouched.
  assert.equal(code.includes('set_aside'), false);
  assert.match(sql, /revoke execute on function public\.return_fund_to_spending\(uuid, integer, text\) from public;/);
  assert.match(sql, /grant execute on function public\.return_fund_to_spending\(uuid, integer, text\) to authenticated;/);
});

test('engine: R is a first-class input (defaults to 0) and available includes it', () => {
  const w = computeWeek({ B: 37500, T: 0, R: 10000, C: 30000 });
  assert.equal(w.R, 10000);
  assert.equal(w.available, 17500);
  assert.equal(w.earnedSurplus, 17500);
  const plain = computeWeek({ B: 37500, T: 0, C: 30000 });
  assert.equal(plain.R, 0);
  assert.equal(plain.available, 7500);
});

test('compute-week: reads fund_returns live for the requested week, passes R, returns fund_returns_cents', () => {
  assert.match(computeWeekTs, /\.from\('fund_returns'\)/);
  assert.match(computeWeekTs, /fundReturnSum = \(frRes\.data \?\? \[\]\)/);
  assert.match(computeWeekTs, /computeWeek\(\{ B, T, R: fundReturnSum, D, C, S: capacitySliceCents, P,/);
  assert.match(computeWeekTs, /fund_returns_cents: result\.R,/);
  // No snapshot column for R: no close snapshot is ever read for
  // returns (the closes select has no fund_returns column and no
  // thisClose.fund_returns read exists) — the read is live.
  assert.equal(computeWeekTs.includes('thisClose.fund_returns'), false);
  const closesSelect = computeWeekTs.match(/\.from\('week_closes'\)\n\s+\.select\('([^']+)'\)/);
  assert.ok(closesSelect, 'week_closes select found');
  assert.equal(closesSelect[1].includes('fund_returns'), false);
  // The set-aside deduction still comes off AFTER R is inside
  // result.available — the return never reduces it.
  assert.match(computeWeekTs, /available_cents: result\.available - \(totalAllowanceDeductionCents - capacitySliceCents\),/);
});

test('week-close: reads fund_returns, passes R in the walk and in the restoration simulation', () => {
  assert.match(weekCloseTs, /\.from\('fund_returns'\)/);
  assert.match(weekCloseTs, /const returnsSum = \(ws: string\) => \(fundReturns \?\? \[\]\)/);
  assert.match(weekCloseTs, /computeWeek\(\{ B, T, R: returnsSum\(ws\), D: Dws, C: Math\.max\(0, Cnet\), S: capacitySlice,/);
  assert.match(weekCloseTs, /week_start: ws, B, T, R: returnsSum\(ws\), S: capacitySliceForWeek\(ws\), charges_cents:/);
});
