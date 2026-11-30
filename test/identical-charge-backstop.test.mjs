// Identical-charge review backstop wiring (owner, Nov 29, 2026).
// Run with: node --test test/identical-charge-backstop.test.mjs
//
// Two identical charges (same merchant, same amount, same card) are
// flagged for review even when same-source or on different days
// (canonical.ts flagLookalikes pass 3, reason 'identical-charge').
// plaid-sync sweeps for pairs the ingestion-time flag missed via
// backstop_identical_charge_duplicates
// (supabase/identical-charge-review-backstop.sql), best-effort after
// every successful sync. The sweep is flagging only: nothing merges
// or resolves. TOIREMORG never flags; dismissed pairs never re-flag.

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const plaidSync = read('../supabase/functions/plaid-sync/index.ts');
const identicalSql = read('../supabase/identical-charge-review-backstop.sql');

test('backstop: plaid-sync calls backstop_identical_charge_duplicates after a successful sync', () => {
  assert.match(plaidSync, /rpc\('backstop_identical_charge_duplicates', \{ p_household_id: householdId \}\)/);
});

test('backstop: identical-charge SQL defines the sweep', () => {
  assert.match(identicalSql, /create or replace function public\.backstop_identical_charge_duplicates\(p_household_id uuid\)/);
  assert.match(identicalSql, /abs\(t2\.date - t1\.date\) <= 30/);
  assert.match(identicalSql, /public\.merchant_rule_squash\(t1\.merchant\) = public\.merchant_rule_squash\(t2\.merchant\)/);
});

test('backstop: identical-charge SQL never flags TOIREMORG and never re-flags a dismissed pair', () => {
  assert.match(identicalSql, /position\('TOIREMORG' in public\.merchant_rule_squash\(t1\.merchant\)\) = 0/);
  assert.match(identicalSql, /position\('TOIREMORG' in public\.merchant_rule_squash\(t2\.merchant\)\) = 0/);
  assert.match(identicalSql, /not exists \(select 1 from public\.duplicate_candidates c/);
  assert.match(identicalSql, /'identical-charge',/);
});
