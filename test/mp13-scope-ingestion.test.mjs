// M-P13 ingestion half (Dec 3, 2026) — run with:
//   node --test test/mp13-scope-ingestion.test.mjs
// Pins the scoped-beats-unscoped preference in matchMerchantRule,
// the ingestion-time matcher in supabase/functions/_shared/
// canonical.ts. Same rule as the SQL fix (PR #156,
// supabase/merchant-rule-scope.sql) and the app's client matcher:
// match tier first, then scoped before unscoped within a tier,
// then pattern length, then earliest created. No network, no
// database; the real code is imported directly (Node type-strips
// .ts). plaid-sync, gmail-poll and ingest-amex-alert ship
// byte-identical copies of canonical.ts, so the tested code IS the
// deployed code — a hash check below pins that identity.
// The merchant names mirror the PH2 proof from the SQL half:
// scoped rule TEST / ['1111'] vs unscoped MP13TEST, both includes.

import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { matchMerchantRule } from '../supabase/functions/_shared/canonical.ts';

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const sha = (p) => createHash('sha256').update(readFileSync(path.join(root, p))).digest('hex');

const scopedShort = {
  pattern_key: 'TEST', pattern_squash: 'TEST', match_type: 'includes',
  display_name: 'SCOPED STORE', scope_suffixes: ['1111'], created_at: '2026-12-03T00:00:01Z',
};
const unscopedLong = {
  pattern_key: 'MP13TEST', pattern_squash: 'MP13TEST', match_type: 'includes',
  display_name: 'UNSCOPED STORE', scope_suffixes: null, created_at: '2026-12-03T00:00:00Z',
};
const unscopedExact = {
  pattern_key: 'MP13TEST STORE', pattern_squash: 'MP13TESTSTORE', match_type: 'includes',
  display_name: 'EXACT STORE', scope_suffixes: null, created_at: '2026-12-03T00:00:00Z',
};
const scopedIncludes = {
  pattern_key: 'TEST', pattern_squash: 'TEST', match_type: 'includes',
  display_name: 'SCOPED INCLUDES', scope_suffixes: ['1111'], created_at: '2026-12-03T00:00:02Z',
};

test('all four canonical.ts copies are byte-identical', () => {
  const shared = sha('supabase/functions/_shared/canonical.ts');
  assert.equal(sha('supabase/functions/plaid-sync/canonical.ts'), shared);
  assert.equal(sha('supabase/functions/gmail-poll/canonical.ts'), shared);
  assert.equal(sha('supabase/functions/ingest-amex-alert/canonical.ts'), shared);
});

test('(a) scoped short-pattern rule beats longer-pattern unscoped rule in the same tier, on the scoped card', () => {
  // Both rules match tier 1 (includes) on 'MP13TEST STORE'; the
  // unscoped pattern is longer, so the old tier-then-length order
  // picked it. Scoped must win now.
  const got = matchMerchantRule([unscopedLong, scopedShort], 'MP13TEST STORE', '1111');
  assert.equal(got?.display_name, 'SCOPED STORE');
});

test('(b) scoped rule is skipped on a different card — unscoped wins', () => {
  const got = matchMerchantRule([unscopedLong, scopedShort], 'MP13TEST STORE', '2222');
  assert.equal(got?.display_name, 'UNSCOPED STORE');
  // Unknown suffix never matches a scoped rule either.
  assert.equal(matchMerchantRule([unscopedLong, scopedShort], 'MP13TEST STORE', '0000')?.display_name, 'UNSCOPED STORE');
  assert.equal(matchMerchantRule([unscopedLong, scopedShort], 'MP13TEST STORE')?.display_name, 'UNSCOPED STORE');
});

test('(c) tier outranks scope — unscoped exact-tier rule beats scoped includes-tier rule', () => {
  const got = matchMerchantRule([scopedIncludes, unscopedExact], 'MP13TEST STORE', '1111');
  assert.equal(got?.display_name, 'EXACT STORE');
});

test('(d) empty scope ranks as unscoped', () => {
  const emptyScope = { ...scopedShort, scope_suffixes: [], display_name: 'EMPTY SCOPE' };
  // Empty scope + longer unscoped pattern: length decides, so the
  // longer unscoped rule wins — empty scope confers no preference.
  assert.equal(
    matchMerchantRule([unscopedLong, emptyScope], 'MP13TEST STORE', '1111')?.display_name,
    'UNSCOPED STORE',
  );
  // And an empty-scope rule applies on any card (unscoped behaviour).
  assert.equal(
    matchMerchantRule([emptyScope], 'TEST STORE', '9999')?.display_name,
    'EMPTY SCOPE',
  );
});

test('length still breaks ties within the same tier + scope, earliest wins on a full tie', () => {
  const scopedLong = { ...scopedShort, pattern_key: 'MP13TEST', pattern_squash: 'MP13TEST', display_name: 'SCOPED LONG' };
  assert.equal(
    matchMerchantRule([scopedShort, scopedLong], 'MP13TEST STORE', '1111')?.display_name,
    'SCOPED LONG',
  );
  const scopedEarly = { ...scopedShort, display_name: 'EARLY', created_at: '2026-12-03T00:00:00Z' };
  const scopedLate = { ...scopedShort, display_name: 'LATE', created_at: '2026-12-03T00:00:09Z' };
  // Same tier, same scope, same length: first in created_at order wins.
  assert.equal(
    matchMerchantRule([scopedLate, scopedEarly], 'TEST STORE', '1111')?.display_name,
    'LATE',
  );
  assert.equal(
    matchMerchantRule([scopedEarly, scopedLate], 'TEST STORE', '1111')?.display_name,
    'EARLY',
  );
});
