// Event spending funds — engine rules (owner, Nov 28, 2026 — core).
// Run with: node --test supabase/tests/event-funds.test.mjs
// Pure helpers from supabase/functions/_shared/engine.mjs (the
// canonical root copy is engine.mjs; test/p2-engine.test.mjs asserts
// all four copies are byte-identical).
//
// OWNER RULE: a charge tagged to an event fund contributes 0 to
// weekly spending — it counts against the fund, not the week. A
// refund on such a purchase nets 0 against the week too (it goes
// back to the fund). Untagged rows are unchanged, and a row with
// no event_fund_id key at all (pre-migration fetch) counts as before.
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  chargeContribution,
  linkedRefundSpendingPortionCents,
} from '../functions/_shared/engine.mjs';

const FUND = '89c23a89-536b-4753-96ee-1dfb72a41aa2';

test('event-fund charge contributes 0 to weekly spending', () => {
  assert.equal(chargeContribution({ kind: 'charge', state: 'verified', amount_cents: 1031, fund_allocation_cents: 0, event_fund_id: FUND }), 0);
});

test('untagged charge is unchanged', () => {
  assert.equal(chargeContribution({ kind: 'charge', state: 'verified', amount_cents: 1031, fund_allocation_cents: 0, event_fund_id: null }), 1031);
});

test('row without the key (pre-migration) counts as before', () => {
  assert.equal(chargeContribution({ kind: 'charge', state: 'verified', amount_cents: 1031, fund_allocation_cents: 0 }), 1031);
});

test('refund on an event-fund purchase nets 0 against the week', () => {
  assert.equal(linkedRefundSpendingPortionCents('charge', 10000, 0, 5000, true), 0);
});

test('refund on an untagged purchase still nets in full', () => {
  assert.equal(linkedRefundSpendingPortionCents('charge', 10000, 0, 5000), 5000);
  assert.equal(linkedRefundSpendingPortionCents('charge', 10000, 0, 5000, false), 5000);
});

test('refund on a fund_charge still nets 0', () => {
  assert.equal(linkedRefundSpendingPortionCents('fund_charge', 10000, 10000, 5000), 0);
});
