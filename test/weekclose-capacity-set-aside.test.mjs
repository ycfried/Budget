// Week-close capacity rule (owner, Dec 20, 2026): the week's own
// set-aside slice reduces charge capacity. Live case: week of
// Dec 13, 2026, B $400, slice $110 ($75 target + $35 manual),
// charges $393.13, debt entering after Extra payments $70.75.
// Old model closed it with $0 new debt (surplus netting only);
// correct new debt is $103.13, outgoing $173.88.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { computeWeek } from '../engine.mjs';
import { simulateWeeks } from '../restoration.mjs';

test('owner Dec 13 week: set-aside slice creates the missing overage', () => {
  const w = computeWeek({ B: 40000, D: 7075, C: 39313, S: 11000, P: 0 });
  assert.equal(w.baseAvailable, 29000);
  assert.equal(w.newDebt, 10313);
  assert.equal(w.outgoingDebt, 17388);
  assert.equal(w.earnedSurplus, 0);
  assert.equal(w.available, -10313);
});

test('no S is the old behaviour exactly', () => {
  const w = computeWeek({ B: 40000, D: 7075, C: 39313, P: 0 });
  assert.equal(w.S, 0);
  assert.equal(w.newDebt, 0);
  assert.equal(w.outgoingDebt, 7075);
  assert.equal(w.earnedSurplus, 687);
});

test('surplus week: slice comes off surplus once, not twice', () => {
  const w = computeWeek({ B: 40000, C: 20000, S: 7500, P: 0 });
  assert.equal(w.earnedSurplus, 12500);
  assert.equal(w.outgoingDebt, 0);
  assert.equal(w.available, 12500);
});

test('slice + debt payment exceeding base becomes new debt', () => {
  const w = computeWeek({ B: 40000, D: 30000, C: 0, S: 15000, P: 30000 });
  assert.equal(w.baseAvailable, -5000);
  assert.equal(w.newDebt, 5000);
  assert.equal(w.outgoingDebt, 5000);
  assert.equal(w.earnedSurplus, 0);
});

test('fund return covers slice excess before temp', () => {
  const w = computeWeek({ B: 40000, C: 39313, S: 11000, R: 10313, P: 0 });
  assert.equal(w.coveredReturn, 10313);
  assert.equal(w.newDebt, 0);
  assert.equal(w.earnedSurplus, 0);
});

test('restoration simulation carries S', () => {
  const sim = simulateWeeks(
    [{ week_start: '2026-12-13', B: 40000, T: 0, R: 0, S: 11000, charges_cents: 39313, debtPaymentCents: 0 }],
    7075,
    { mode: 'off' },
  );
  assert.equal(sim.outgoingDebt, 17388);
  assert.equal(sim.totalSurplus, 0);
});

test('week-close and compute-week gate the rule at Dec 13 and never double-net', () => {
  const close = readFileSync(new URL('../supabase/functions/week-close/index.ts', import.meta.url), 'utf8');
  assert.match(close, /CAPACITY_RULE_FROM_WEEK = '2026-12-13'/);
  assert.match(close, /S: capacitySlice/);
  assert.match(close, /ws >= CAPACITY_RULE_FROM_WEEK\s*\n\s*\? earnedAfterSetAside/);
  const compute = readFileSync(new URL('../supabase/functions/compute-week/index.ts', import.meta.url), 'utf8');
  assert.match(compute, /weekStart >= '2026-12-13' \? totalAllowanceDeductionCents : 0/);
  assert.match(compute, /totalAllowanceDeductionCents - capacitySliceCents/);
});
