// Readable merchant names (owner, Dec 20, 2026 — APLPAY /
// CASH APP*PERSON) — run with:
//   node --test test/merchant-aplpay-readable-names.test.mjs
// Pure helpers in supabase/functions/_shared/canonical.ts, imported
// directly (Node type-strips .ts); plaid-sync, gmail-poll and
// ingest-amex-alert ship identical copies (pinned below), so the
// tested code IS the deployed code.
//
// Live rows behind this (owner household, read-only check
// Dec 20, 2026): "APLPAY 360K FOR YALDBROOKLYN" $54.00 charge
// (excluded duplicate of the Yaldei gift), "APLPAY CHARIDY
// JEWISLOS ANGELES" $180.00 charity, "CASH APP*MOTTI BROOK" and
// "CASH APP*YEHOSHUA FRIEDMA" with p2p_method cash_app. No
// APLPAY / SQ / TST / CHARIDY merchant rule exists in any
// household, so cleaning at ingestion breaks no taught rule.

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  applyMerchantRuleToMerchant,
  canonicalHash,
  charityHintForMerchant,
  classifyMerchantOnly,
  merchantRuleKey,
  normalizeMerchant,
  readableMerchantName,
} from '../supabase/functions/_shared/canonical.ts';
import { normalizeMerchant as refundNormalize } from '../refundSuggestions.mjs';

// --- APLPAY / payment prefixes ------------------------------------

test('aplpay: live Charidy row reads as the merchant, split readable', () => {
  assert.equal(
    readableMerchantName('APLPAY CHARIDY JEWISLOS ANGELES'),
    'CHARIDY JEWIS LOS ANGELES',
  );
});

test('aplpay: live Yald row reads as the merchant, split readable', () => {
  assert.equal(
    readableMerchantName('APLPAY 360K FOR YALDBROOKLYN'),
    '360K FOR YALD BROOKLYN',
  );
});

test('aplpay: case and separator variants strip', () => {
  assert.equal(readableMerchantName('AplPay MAC KENZIE CH'), 'MAC KENZIE CH');
  assert.equal(readableMerchantName('APPLE PAY WALMART'), 'WALMART');
  assert.equal(readableMerchantName('APPLEPAY*TARGET'), 'TARGET');
  assert.equal(readableMerchantName('APL PAY STARBUCKS'), 'STARBUCKS');
});

test('processor prefixes strip (SQ / TST / PYMT)', () => {
  assert.equal(readableMerchantName('SQ *BLUE BOTTLE'), 'BLUE BOTTLE');
  assert.equal(readableMerchantName('TST*SWEETGREEN'), 'SWEETGREEN');
  assert.equal(readableMerchantName('PYMT*NETFLIX'), 'NETFLIX');
});

test('a bare prefix never empties the name', () => {
  assert.equal(readableMerchantName('APLPAY'), 'APLPAY');
  assert.equal(readableMerchantName('CASH APP'), 'CASH APP');
  assert.equal(readableMerchantName('VENMO'), 'VENMO');
  assert.equal(readableMerchantName('PAYPAL'), 'PAYPAL');
});

// --- P2P wrappers -> person ---------------------------------------

test('cash app wrapper reads as the person', () => {
  assert.equal(readableMerchantName('CASH APP*MOTTI BROOK'), 'MOTTI BROOK');
  assert.equal(readableMerchantName('CASH APP*YEHOSHUA FRIEDMA'), 'YEHOSHUA FRIEDMA');
  assert.equal(readableMerchantName('CASHAPP*MOTTI BROOK'), 'MOTTI BROOK');
});

test('paypal / venmo wrappers read as the person', () => {
  assert.equal(readableMerchantName('PAYPAL *SOME MERCHANT'), 'SOME MERCHANT');
  assert.equal(readableMerchantName('PAYPAL*JOHN DOE'), 'JOHN DOE');
  assert.equal(readableMerchantName('VENMO *JANE DOE'), 'JANE DOE');
});

test('zelle to/from reads as the person', () => {
  assert.equal(readableMerchantName('ZELLE TO CHONI MARASOW'), 'CHONI MARASOW');
  assert.equal(readableMerchantName('ZELLE FROM AVRAHAM FRIEDMAN'), 'AVRAHAM FRIEDMAN');
});

test('bare CASH APP stays a different merchant from CASH APP*PERSON', () => {
  // Owner ruling, Dec 5, 2026: the part after * is the person;
  // bare Cash App is not the same merchant.
  assert.notEqual(
    normalizeMerchant('CASH APP'),
    normalizeMerchant('CASH APP*MOTTI BROOK'),
  );
});

// --- Concatenated split: conservative, no invented spelling -------

test('concatenated place/org tails split, spelling untouched', () => {
  assert.equal(readableMerchantName('YALDBROOKLYN'), 'YALD BROOKLYN');
  assert.equal(readableMerchantName('JEWISLOS ANGELES'), 'JEWIS LOS ANGELES');
  // JEWIS is never "corrected" to JEWISH — uncertain stays uncertain.
  assert.ok(!readableMerchantName('JEWISLOS ANGELES').includes('JEWISH'));
  assert.equal(readableMerchantName('CHARIDYJEWISH'), 'CHARIDY JEWISH');
});

test('ordinary names are untouched', () => {
  assert.equal(readableMerchantName('AMAZON MARKEPLACE NA PA'), 'AMAZON MARKEPLACE NA PA');
  assert.equal(readableMerchantName('TRADER JOES'), 'TRADER JOES');
  assert.equal(readableMerchantName('BROOKLYN'), 'BROOKLYN');
  assert.equal(readableMerchantName('JEWISH'), 'JEWISH');
  assert.equal(readableMerchantName('MACKENZIE'), 'MACKENZIE');
  assert.equal(readableMerchantName('  amazon  '), 'AMAZON');
});

// --- Hash / rule-key consistency ----------------------------------

test('bank APLPAY row and email clean row hash identically', async () => {
  const bank = await canonicalHash('APLPAY CHARIDY JEWISLOS ANGELES', '2026-11-22', 18000, '1005');
  const email = await canonicalHash('CHARIDY JEWIS LOS ANGELES', '2026-11-22', 18000, '1005');
  assert.equal(bank, email);
});

test('rule key: wrapper-taught and cleaned spellings key identically', () => {
  assert.equal(merchantRuleKey('CASH APP*MOTTI BROOK'), merchantRuleKey('MOTTI BROOK'));
  assert.equal(merchantRuleKey('APLPAY CHARIDY JEWISLOS ANGELES'), 'CHARIDY JEWIS LOS ANGELES');
  assert.equal(merchantRuleKey('=TENYADKALLAHGEMACH'), 'TENYADKALLAHGEMACH');
});

test('refundSuggestions copy normalizes identically', () => {
  for (const name of [
    'APLPAY CHARIDY JEWISLOS ANGELES',
    'APLPAY 360K FOR YALDBROOKLYN',
    'CASH APP*MOTTI BROOK',
    'PAYPAL *SOME MERCHANT',
    'AMAZON MARKEPLACE NA PA',
  ]) {
    assert.equal(refundNormalize(name), normalizeMerchant(name), name);
  }
});

// --- Charity hint: hint only, never auto-reclassify ---------------

test('charidy hints charity; uncertain names hint nothing', () => {
  assert.equal(charityHintForMerchant('APLPAY CHARIDY JEWISLOS ANGELES'), 'CHARIDY');
  assert.equal(charityHintForMerchant('CHARIDY'), 'CHARIDY');
  assert.equal(charityHintForMerchant('360K FOR YALD BROOKLYN'), null);
  assert.equal(charityHintForMerchant('WALMART'), null);
});

test('cleaning never reclassifies: Charidy alone stays a charge', () => {
  // No auto-reclassify of uncertain rows: CHARITY_PATTERN is
  // unchanged, so a Charidy money-out row classifies exactly as
  // before — the app surfaces the hint and the owner decides.
  assert.equal(classifyMerchantOnly('APLPAY CHARIDY JEWISLOS ANGELES', 18000), 'charge');
  assert.equal(classifyMerchantOnly('360K FOR YALD BROOKLYN', 5400), 'charge');
});

// --- Method survives cleaning -------------------------------------

test('applyMerchantRule: wrapper row stores person + cash_app method', () => {
  const ruled = applyMerchantRuleToMerchant([], 'CASH APP*MOTTI BROOK', 20000, '1005');
  assert.equal(ruled.merchant, 'MOTTI BROOK');
  assert.equal(ruled.p2pMethod, 'cash_app');
  assert.equal(ruled.kindOverride, null);
});

test('applyMerchantRule: paypal/venmo wrappers stamp their method', () => {
  assert.equal(applyMerchantRuleToMerchant([], 'PAYPAL *JOHN DOE', 1000).p2pMethod, 'paypal');
  assert.equal(applyMerchantRuleToMerchant([], 'VENMO *JANE DOE', 1000).p2pMethod, 'venmo');
  assert.equal(applyMerchantRuleToMerchant([], 'APLPAY WALMART', 1000).p2pMethod, null);
  assert.equal(applyMerchantRuleToMerchant([], 'APLPAY WALMART', 1000).merchant, 'WALMART');
});

test("applyMerchantRule: taught 'not_p2p' still wins over detection", () => {
  const rules = [{
    pattern_key: 'MOTTI BROOK',
    pattern_squash: 'MOTTIBROOK',
    match_type: 'exact',
    display_name: 'MOTTI BROOK',
    p2p_method: 'not_p2p',
  }];
  const ruled = applyMerchantRuleToMerchant(rules, 'CASH APP*MOTTI BROOK', 20000, '1005');
  assert.equal(ruled.p2pMethod, null);
  assert.equal(ruled.p2pTaught, true);
});

// --- Every copy in step -------------------------------------------

test('canonical copies are identical (all four)', () => {
  const base = readFileSync('supabase/functions/_shared/canonical.ts', 'utf8');
  for (const path of [
    'supabase/functions/plaid-sync/canonical.ts',
    'supabase/functions/gmail-poll/canonical.ts',
    'supabase/functions/ingest-amex-alert/canonical.ts',
  ]) {
    assert.equal(readFileSync(path, 'utf8'), base, path);
  }
});

test('resolve-merchant-domain cleaner strips APLPAY / wrappers', () => {
  const src = readFileSync('supabase/functions/resolve-merchant-domain/index.ts', 'utf8');
  assert.match(src, /APLPAY/);
  assert.match(src, /CASH\\s\*APP\|PAYPAL\|VENMO/);
});

test('SQL merchant_rule_key strips the same prefixes', () => {
  const sql = readFileSync('supabase/merchant-aplpay-readable-names.sql', 'utf8');
  assert.match(sql, /merchant_rule_key/);
  assert.match(sql, /APLPAY/);
  assert.match(sql, /CASH\\s\*APP\|PAYPAL\|VENMO/);
  // No transaction rewrite, no reclassify in the SQL half.
  assert.ok(!/update\s+public\.transactions/i.test(sql));
});
