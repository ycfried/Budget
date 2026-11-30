// P2P payment-method detection tests — run with:
//   node --test test/p2p-method.test.mjs
// Pure helper (no network, no real database). The helper lives in
// supabase/functions/_shared/canonical.ts and is imported directly
// (Node type-strips .ts); plaid-sync, gmail-poll and
// ingest-amex-alert ship identical copies, so the tested code IS the
// deployed code. Spec: owner, Nov 29, 2026 — detect the P2P method
// (Zelle / PayPal / Venmo / Cash App) from the RAW bank description
// at ingestion, before the merchant name is cleaned. Matching
// mirrors the app-side MerchantKeywordMatch (Swift): word-boundary,
// case-insensitive, longest keyword wins. The stored slug is
// transactions.p2p_method ('cash app' and 'cashapp' both map to
// 'cash_app').

import test from 'node:test';
import assert from 'node:assert/strict';
import {
  buildBankClaimUpdate,
  canonicalHash,
  detectP2PMethod,
} from '../supabase/functions/_shared/canonical.ts';

// --- detectP2PMethod: the live merchant names ------------------------
// (verified against the real live rows the app-side detection in
// commit 58ae360 was checked against).

test('zelle: "ZELLE TO ..." rows detect as zelle', () => {
  assert.equal(detectP2PMethod('ZELLE TO CONSTANZA PINA UBILLA'), 'zelle');
  assert.equal(detectP2PMethod('ZELLE TO CHONI MARASOW'), 'zelle');
  assert.equal(detectP2PMethod('ZELLE TO CHABAD OF CABIN-GLENN-BROOK'), 'zelle');
  assert.equal(detectP2PMethod('ZELLE TO KOACH ASSOCIATION INC.'), 'zelle');
});

test('zelle: bare "ZELLE" and lowercase match', () => {
  assert.equal(detectP2PMethod('ZELLE'), 'zelle');
  assert.equal(detectP2PMethod('zelle to foo'), 'zelle');
});

test('zelle: "HAZELLE BAKERY" does NOT match (word boundary)', () => {
  assert.equal(detectP2PMethod('HAZELLE BAKERY'), null);
  assert.equal(detectP2PMethod('MYZELLE'), null);
  // A digit right after the keyword is a word character — no match.
  assert.equal(detectP2PMethod('ZELLE2'), null);
});

test('venmo: bare "VENMO" and lowercase match', () => {
  assert.equal(detectP2PMethod('VENMO'), 'venmo');
  assert.equal(detectP2PMethod('venmo payment'), 'venmo');
});

test('cash app: spaced and one-word spellings both map to cash_app', () => {
  assert.equal(detectP2PMethod('CASH APP*CHAI FRIEDMAN VIS 1126'), 'cash_app');
  assert.equal(detectP2PMethod('CASHAPP'), 'cash_app');
  assert.equal(detectP2PMethod('cash app payment'), 'cash_app');
});

test('paypal: merchant and purchase rows match', () => {
  assert.equal(detectP2PMethod('VAADHAKOHOL PURCHASE PAYPAL ACH WEB'), 'paypal');
  assert.equal(detectP2PMethod('PAYPAL *SOME MERCHANT'), 'paypal');
});

test('non-P2P names and empty input return null', () => {
  assert.equal(detectP2PMethod('AMAZON'), null);
  assert.equal(detectP2PMethod('CHONI MARASOW'), null);
  assert.equal(detectP2PMethod(''), null);
  assert.equal(detectP2PMethod(null), null);
  assert.equal(detectP2PMethod(undefined), null);
});

// --- buildBankClaimUpdate carries the marker ------------------------
// A bank tx claiming an email row sets the marker from the bank tx's
// raw name. A null derivation leaves the stored value alone, so a
// manually set marker is never blanked by a re-delivery.

test('claim: p2pMethod is set on the claimed row when derived', async () => {
  const hash = await canonicalHash('AMAZON', '2026-11-24', 530, '1005');
  const update = await buildBankClaimUpdate(
    { source: 'amex_alert', state: 'verified', excluded: false, date: '2026-11-24' },
    {
      merchant: 'AMAZON', amountCents: 530, cardSuffix: '1005',
      txId: 'plaid-tx-1', pendingTxId: null,
      date: '2026-11-26', state: 'verified', hash, p2pMethod: 'zelle',
    },
  );
  assert.equal(update.p2p_method, 'zelle');
});

test('claim: no p2pMethod derived means the key is absent (stored value kept)', async () => {
  const hash = await canonicalHash('AMAZON', '2026-11-24', 530, '1005');
  const update = await buildBankClaimUpdate(
    { source: 'amex_alert', state: 'verified', excluded: false, date: '2026-11-24' },
    {
      merchant: 'AMAZON', amountCents: 530, cardSuffix: '1005',
      txId: 'plaid-tx-1', pendingTxId: null,
      date: '2026-11-26', state: 'verified', hash, p2pMethod: null,
    },
  );
  assert.equal('p2p_method' in update, false);
});
