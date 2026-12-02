// plaid-sync payee resolution tests (Dec 2, 2026 — Tidewater $160).
// Run with: node --test test/plaid-sync-payee-resolution.test.mjs
//
// The live case: the Dec 2 $160 Tidewater payment arrived from Plaid
// with only a generic description — name "ONLINE TRANSFER / PAYMENT:
// DEBIT", merchant_name null, counterparties [], payment_meta all
// null, original_description identical to name. NO Plaid field
// carries the payee (settled by a read-only /transactions/get
// re-fetch with include_original_description). That row stays
// generic; the resolver exists so the NEXT such transfer resolves
// when Plaid does carry the payee.
//
// Rules pinned here:
//   * resolution runs ONLY on a generic transfer name — ordinary
//     merchants are never renamed by it;
//   * payment_meta.payee wins, then the top counterparty (HIGH or
//     VERY_HIGH only, merchant / financial_institution preferred on
//     ties), then a "PL*" payee token in original_description;
//   * a low/medium-confidence counterparty is ignored (a wrong
//     payee is worse than a generic name);
//   * two counterparties disagreeing at equal confidence -> null;
//   * a counterparty whose own name is generic is ignored;
//   * P2P detection is untouched (raw name still carries the method);
//   * pending and posted versions of one transaction resolve
//     identically (deterministic per payload), so the pending→posted
//     link never breaks on a renamed merchant.
//
// Pure-function tests (resolvePlaidPayeeName / isGenericTransferName,
// imported from _shared/canonical.ts — Node type-strips .ts) plus
// source assertions on plaid-sync/index.ts, which cannot execute
// under Node (it calls Deno.serve at import).

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  detectP2PMethod,
  isGenericTransferName,
  resolvePlaidPayeeName,
} from '../supabase/functions/_shared/canonical.ts';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const plaidSync = read('../supabase/functions/plaid-sync/index.ts');

// The exact Dec 2 Tidewater payload, as returned by the read-only
// /transactions/get re-fetch (include_original_description: true).
const TIDEWATER_DEC2 = {
  transaction_id: 'keOaRKz5R4u338YEXPobszoL9b4DMgUbMQKkY',
  amount: 160,
  date: '2026-12-02',
  authorized_date: null,
  pending: false,
  name: 'Online Transfer / Payment: Debit',
  merchant_name: null,
  original_description: 'Online Transfer / Payment: Debit',
  payment_channel: 'other',
  counterparties: [],
  payment_meta: {
    by_order_of: null,
    payee: null,
    payer: null,
    payment_method: null,
    payment_processor: null,
    ppd_id: null,
    reason: null,
    reference_number: null,
  },
  personal_finance_category: {
    confidence_level: 'HIGH',
    detailed: 'TRANSFER_OUT_ACCOUNT_TRANSFER',
    primary: 'TRANSFER_OUT',
  },
};

function genericTx(overrides = {}) {
  return {
    name: 'Online Transfer / Payment: Debit',
    merchant_name: null,
    original_description: null,
    counterparties: [],
    payment_meta: {},
    ...overrides,
  };
}

// --- 1. Generic-name detection -------------------------------------------
test('isGenericTransferName: generic transfer strings are generic', () => {
  for (const name of [
    'ONLINE TRANSFER / PAYMENT: DEBIT',
    'Online Transfer / Payment: Debit',
    'TRANSFER',
    'WIRE TRANSFER FEE DOMESTIC OUTGOING',
    'ACH DEBIT',
    'ELECTRONIC TRANSFER',
  ]) {
    assert.equal(isGenericTransferName(name), true, name);
  }
});

test('isGenericTransferName: specific names are NOT generic', () => {
  for (const name of [
    'TIDEWATER PROPERTY MANAGEMENT',
    'INTERNAL TRANSFER CREDIT: SAVINGS',
    'PAYMENT - THANK YOU',
    'ZELLE PAYMENT TO ELLA SELLEI',
    'CHECK DEPOSIT',
    'AMAZON',
    '',
  ]) {
    assert.equal(isGenericTransferName(name), false, name || '(empty)');
  }
});

// --- 2. payment_meta.payee ------------------------------------------------
test('payee resolves from payment_meta.payee', () => {
  const resolved = resolvePlaidPayeeName(genericTx({
    payment_meta: { payee: 'Tidewater Property Management' },
  }));
  assert.deepEqual(resolved, { name: 'Tidewater Property Management', source: 'payment_meta.payee' });
});

test('payment_meta.payee of null / blank does not resolve', () => {
  assert.equal(resolvePlaidPayeeName(genericTx({ payment_meta: { payee: null } })), null);
  assert.equal(resolvePlaidPayeeName(genericTx({ payment_meta: { payee: '   ' } })), null);
  assert.equal(resolvePlaidPayeeName(genericTx({ payment_meta: {} })), null);
});

// --- 3. Counterparties ------------------------------------------------------
test('counterparty resolves at HIGH and VERY_HIGH confidence', () => {
  for (const level of ['HIGH', 'VERY_HIGH']) {
    const resolved = resolvePlaidPayeeName(genericTx({
      counterparties: [{ name: 'Tidewater Property Management', type: 'merchant', confidence_level: level }],
    }));
    assert.deepEqual(resolved, { name: 'Tidewater Property Management', source: 'counterparty' }, level);
  }
});

test('counterparty is ignored at MEDIUM and LOW confidence', () => {
  for (const level of ['MEDIUM', 'LOW']) {
    assert.equal(
      resolvePlaidPayeeName(genericTx({
        counterparties: [{ name: 'Tidewater Property Management', type: 'merchant', confidence_level: level }],
      })),
      null,
      level,
    );
  }
});

test('counterparties disagreeing at equal confidence stay generic', () => {
  assert.equal(
    resolvePlaidPayeeName(genericTx({
      counterparties: [
        { name: 'Tidewater Property Management', type: 'merchant', confidence_level: 'HIGH' },
        { name: 'Someone Else LLC', type: 'merchant', confidence_level: 'HIGH' },
      ],
    })),
    null,
  );
});

test('counterparties agreeing at equal confidence resolve; higher confidence wins', () => {
  assert.deepEqual(
    resolvePlaidPayeeName(genericTx({
      counterparties: [
        { name: 'Tidewater Property Management', type: 'merchant', confidence_level: 'HIGH' },
        { name: 'Tidewater Property Management', type: 'other', confidence_level: 'HIGH' },
      ],
    })),
    { name: 'Tidewater Property Management', source: 'counterparty' },
  );
  assert.deepEqual(
    resolvePlaidPayeeName(genericTx({
      counterparties: [
        { name: 'Someone Else LLC', type: 'merchant', confidence_level: 'HIGH' },
        { name: 'Tidewater Property Management', type: 'merchant', confidence_level: 'VERY_HIGH' },
      ],
    })),
    { name: 'Tidewater Property Management', source: 'counterparty' },
  );
});

test('a generic counterparty name is ignored', () => {
  assert.equal(
    resolvePlaidPayeeName(genericTx({
      counterparties: [{ name: 'TRANSFER', type: 'merchant', confidence_level: 'VERY_HIGH' }],
    })),
    null,
  );
});

// --- 4. original_description PL* token --------------------------------------
test('payee token parses from original_description after PL*', () => {
  assert.deepEqual(
    resolvePlaidPayeeName(genericTx({ original_description: 'PL*TidewaterProp' })),
    { name: 'TidewaterProp', source: 'original_description' },
  );
});

test('PL* token never swallows a trailing reference number', () => {
  assert.deepEqual(
    resolvePlaidPayeeName(genericTx({ original_description: 'PL*TidewaterProp 9002671337963' })),
    { name: 'TidewaterProp', source: 'original_description' },
  );
});

test('original_description without PL* does not resolve', () => {
  assert.equal(
    resolvePlaidPayeeName(genericTx({ original_description: 'Online Transfer / Payment: Debit' })),
    null,
  );
});

test('payment_meta.payee beats a PL* token (resolution order)', () => {
  assert.deepEqual(
    resolvePlaidPayeeName(genericTx({
      payment_meta: { payee: 'Tidewater Property Management' },
      original_description: 'PL*TidewaterProp',
    })),
    { name: 'Tidewater Property Management', source: 'payment_meta.payee' },
  );
});

// --- 5. The Dec 2 Tidewater row itself ---------------------------------------
test('the Dec 2 Tidewater payload resolves to nothing (stays generic)', () => {
  assert.equal(resolvePlaidPayeeName(TIDEWATER_DEC2), null);
});

// --- 6. Non-generic names are untouched ---------------------------------------
test('a specific merchant name is never re-resolved', () => {
  assert.equal(
    resolvePlaidPayeeName({ merchant_name: 'TIDEWATER PROPERTY MANAGEMENT', name: 'TIDEWATER PROPERTY MANAGEMENT' }),
    null,
  );
  assert.equal(
    resolvePlaidPayeeName({ merchant_name: 'AMAZON', name: 'AMAZON', payment_meta: { payee: 'Someone' } }),
    null,
  );
});

test('a generic merchant_name with a specific tx.name resolves to the name', () => {
  assert.deepEqual(
    resolvePlaidPayeeName({ merchant_name: 'TRANSFER', name: 'TIDEWATER PROPERTY MANAGEMENT' }),
    { name: 'TIDEWATER PROPERTY MANAGEMENT', source: 'name' },
  );
});

// --- 7. P2P untouched ----------------------------------------------------------
test('P2P detection still reads the raw name; resolver leaves P2P rows alone', () => {
  assert.equal(detectP2PMethod('ZELLE TO ELLA SELLEI'), 'zelle');
  assert.equal(
    resolvePlaidPayeeName({ merchant_name: 'ELLA SELLEI', name: 'ZELLE PAYMENT TO ELLA SELLEI' }),
    null,
  );
});

// --- 8. Pending→posted re-derive ------------------------------------------------
test('pending and posted versions of one transaction resolve identically', () => {
  const base = genericTx({
    payment_meta: { payee: 'Tidewater Property Management' },
  });
  assert.deepEqual(resolvePlaidPayeeName({ ...base, pending: true }), resolvePlaidPayeeName({ ...base, pending: false }));
  assert.deepEqual(resolvePlaidPayeeName({ ...TIDEWATER_DEC2, pending: true }), null);
});

// --- 9. Caller wiring (source assertions on plaid-sync/index.ts) ----------------
test('sync requests include_original_description', () => {
  assert.match(plaidSync, /\/transactions\/sync[\s\S]*?options:\s*\{\s*include_original_description:\s*true\s*\}/);
});

test('upsertPlaidTx resolves the payee and keeps classification on the original name', () => {
  assert.match(plaidSync, /const payee = resolvePlaidPayeeName\(tx\);/);
  assert.match(plaidSync, /normalizeMerchant\(payee\?\.name \?\? merchantRaw\)/);
  assert.match(plaidSync, /classifyKind\(tx, merchantRaw,/);
});

test('arrivals block uses the same payee resolution', () => {
  assert.match(plaidSync, /const arrivalPayee = resolvePlaidPayeeName\(tx\);/);
});

test('insert row stores the raw Plaid name for provenance', () => {
  assert.match(plaidSync, /plaid_raw_name: plaidRawName,/);
  assert.match(plaidSync, /const plaidRawName = String\(tx\.name \?\? ''\)/);
});

test('a fired resolution is traced in the audit log on insert', () => {
  assert.match(plaidSync, /action: 'Plaid payee resolved'/);
});

test('migration file adds the provenance column, single ADD COLUMN, no backfill', () => {
  const sql = read('../supabase/add-plaid-raw-name-column.sql');
  assert.match(sql, /alter table public\.transactions add column if not exists plaid_raw_name text;/i);
  assert.doesNotMatch(sql, /update public\.transactions/i);
});
