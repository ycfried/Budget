// Week-close capacity rule (owner, Dec 20, 2026): the week's own
// set-aside slice reduces charge capacity. Live case: week of
// Dec 13, 2026, B $400, slice $110 ($75 target + $35 manual),
// charges $393.13, debt entering after Extra payments $70.75.
// Old model closed it with $0 new debt (surplus netting only);
// correct new debt is $103.13, outgoing $173.88. The owner then
// approved the same correction for Nov 29 (Model B slice $75:
// $50 manual counted toward the $75 target) and Dec 6 (additive
// slice $125), moving the gate to Nov 29 — chain below.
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

test('owner chain Nov 29 + Dec 6 + Dec 13: slices add exactly $200', () => {
  // Stored closes before the gate move: Nov 29 outgoing $78.95,
  // Dec 6 $377.87 (incl. $16.95 late Amazon in charges $914.73,
  // returns $215.81), Dec 13 $186.57 (charges $405.82 after late
  // rows; Extra payments $307.12 in that week). Charges here are
  // the close-algebra figures those stored rows imply.
  const nov29 = computeWeek({ B: 40000, D: 0, C: 47895, S: 7500, P: 0 });
  assert.equal(nov29.outgoingDebt, 15395); // $78.95 + $75 Model B slice
  const dec6 = computeWeek({ B: 40000, D: nov29.outgoingDebt, C: 91473, R: 21581, S: 12500, P: 0 });
  assert.equal(dec6.outgoingDebt, 57787); // $377.87 + $200 cumulative
  const dec13 = computeWeek({
    B: 40000, D: dec6.outgoingDebt - 30712, C: 40582, S: 11000, P: 0,
  });
  assert.equal(dec13.outgoingDebt, 38657); // $186.57 + $200
});

test('week-close and compute-week gate the rule at Nov 29, Model B slice, never double-net', () => {
  const close = readFileSync(new URL('../supabase/functions/week-close/index.ts', import.meta.url), 'utf8');
  assert.match(close, /CAPACITY_RULE_FROM_WEEK = '2026-11-29'/);
  // Nov 29 slice is Model B max(target, moved), Dec 6+ additive;
  // allowance debt payments (allowanceOut minus moved) add in full.
  assert.match(close, /ws >= '2026-12-06'\s*\n\s*\? target \+ moved\s*\n\s*: Math\.max\(target, moved\)/);
  assert.match(close, /const debtAllowance = \(allowanceOutByWeek\.get\(ws\) \?\? 0\) - moved;/);
  assert.match(close, /S: capacitySlice/);
  assert.match(close, /ws >= CAPACITY_RULE_FROM_WEEK\s*\n\s*\? earnedAfterSetAside/);
  const compute = readFileSync(new URL('../supabase/functions/compute-week/index.ts', import.meta.url), 'utf8');
  assert.match(compute, /weekStart >= '2026-11-29'\s*\n\s*\? setAsideTotalCents \+ \(thisClose \? closedDebtAllowanceCents : debtAllowanceCents\)/);
  assert.match(compute, /responseDeductionCents - capacitySliceCents/);
});
