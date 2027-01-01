// Teller server tests — run with:
//   node --test supabase/tests/teller.test.mjs
// Pure helpers from supabase/functions/_shared/teller.ts (mapping,
// cross-provider dedupe budget, webhook + enrollment signatures),
// imported directly (Node type-strips .ts), same style as
// auto-merge.test.mjs. The Edge Function bodies need Deno + a live
// database and are not exercised here; docs/TELLER.md lists the
// sandbox proof still owed.

import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac, generateKeyPairSync, sign } from 'node:crypto';
import {
  disappearedPendingDecision,
  enrollmentCoveredBy,
  mapTellerTx,
  parseAmountCents,
  parseTellerSignatureHeader,
  plaidBudgetDecision,
  syncWindowStart,
  tellerAmountToStageCents,
  verifyEnrollmentSignatures,
  verifyTellerWebhookSignature,
} from '../functions/_shared/teller.ts';

const credit = { id: 'acc_1', name: 'Amex Gold', type: 'credit', subtype: 'credit_card', last_four: '1005' };
const checking = { id: 'acc_2', name: 'Checking', type: 'depository', subtype: 'checking', last_four: '6789' };
const tx = (over = {}) => ({
  id: 'txn_1', account_id: 'acc_1', date: '2026-12-15', amount: '42.50',
  description: 'AMAZON MKTPLACE', status: 'posted', type: 'card_payment',
  details: { category: 'shopping', counterparty: { name: 'Amazon', type: 'merchant' } },
  ...over,
});

// --- amount parsing / sign convention ---------------------------------

test('parseAmountCents is exact decimal, rejects junk', () => {
  assert.equal(parseAmountCents('19.99'), 1999);
  assert.equal(parseAmountCents('-86.46'), -8646);
  assert.equal(parseAmountCents('100'), 10000);
  assert.equal(parseAmountCents('0.5'), 50);
  assert.equal(parseAmountCents('1.005'), null);
  assert.equal(parseAmountCents('abc'), null);
  assert.equal(parseAmountCents(''), null);
  assert.equal(parseAmountCents(null), null);
});

test('sign: credit purchase positive stays positive (charge)', () => {
  assert.equal(tellerAmountToStageCents('42.50', 'credit'), 4250);
  assert.equal(tellerAmountToStageCents('-500.00', 'credit'), -50000); // payment/refund
});

test('sign: depository outflow negative flips to positive charge', () => {
  assert.equal(tellerAmountToStageCents('-42.50', 'depository'), 4250);
  assert.equal(tellerAmountToStageCents('1000.00', 'depository'), -100000); // deposit inflow
  assert.equal(tellerAmountToStageCents('0.00', 'depository'), 0);
});

// --- mapping ------------------------------------------------------------

test('map: merchant counterparty wins, external id prefixed, suffix from last_four', () => {
  const { mapped } = mapTellerTx(tx({ type: 'purchase' }), credit);
  assert.equal(mapped.externalId, 'teller:txn_1');
  assert.equal(mapped.merchant, 'AMAZON');
  assert.equal(mapped.amountCents, 4250);
  assert.equal(mapped.cardSuffix, '1005');
  assert.equal(mapped.state, 'verified');
  assert.equal(mapped.kind, 'charge');
});

test('map: pending -> provisional; person counterparty keeps description (Zelle words)', () => {
  const { mapped } = mapTellerTx(tx({
    status: 'pending', amount: '-200.00', description: 'Zelle payment to Ella',
    details: { counterparty: { name: 'Ella', type: 'person' } },
  }), checking);
  assert.equal(mapped.state, 'provisional');
  assert.equal(mapped.merchant, 'ZELLE PAYMENT TO ELLA');
  assert.equal(mapped.amountCents, 20000);
});

test('map: card_payment type is payment kind, never refund', () => {
  const { mapped } = mapTellerTx(tx({ amount: '-500.00', description: 'AUTOPAY' }), credit);
  assert.equal(mapped.kind, 'payment');
});

test('map: checking deposit inflow is income; credit refund stays refund', () => {
  const dep = mapTellerTx(tx({
    amount: '1000.00', description: 'MOBILE DEPOSIT', details: {}, type: 'deposit',
  }), checking).mapped;
  assert.equal(dep.kind, 'income');
  const ref = mapTellerTx(tx({ amount: '-42.50', type: 'purchase' }), credit).mapped;
  assert.equal(ref.kind, 'refund');
});

test('map: unusable rows skip with a reason, never guess', () => {
  assert.deepEqual(mapTellerTx(tx({ id: '' }), credit), { skip: 'missing-id' });
  assert.deepEqual(mapTellerTx(tx({ date: '12/15/2026' }), credit), { skip: 'invalid-date' });
  assert.deepEqual(mapTellerTx(tx({ amount: 'x' }), credit), { skip: 'invalid-amount' });
  assert.deepEqual(mapTellerTx(tx({ status: 'processing' }), credit), { skip: 'unknown-status' });
});

test('map: missing last_four -> 0000 suffix', () => {
  const { mapped } = mapTellerTx(tx(), { ...credit, last_four: null });
  assert.equal(mapped.cardSuffix, '0000');
});

// --- cross-provider dedupe budget ---------------------------------------

test('budget: both providers see both identical purchases -> both Teller copies skip', () => {
  assert.equal(plaidBudgetDecision(2, 0), 'skip-plaid-duplicate');
  assert.equal(plaidBudgetDecision(2, 1), 'skip-plaid-duplicate');
});

test('budget: Plaid 1, Teller 2 identical -> first skips, second inserts', () => {
  assert.equal(plaidBudgetDecision(1, 0), 'skip-plaid-duplicate');
  assert.equal(plaidBudgetDecision(1, 1), 'insert');
});

test('budget: Teller only -> identical purchases both insert', () => {
  assert.equal(plaidBudgetDecision(0, 0), 'insert');
  assert.equal(plaidBudgetDecision(0, 1), 'insert');
});

// --- duplicate enrollment coverage --------------------------------------

test('coverage: same institution + all accounts covered -> duplicate', () => {
  assert.equal(enrollmentCoveredBy(
    'American Express', [{ lastFour: '1005', name: 'Gold' }],
    'american express', [{ lastFour: '1005', name: 'Gold' }, { lastFour: '2002', name: 'Blue' }],
  ), true);
});

test('coverage: different institution, uncovered account, or missing name -> not duplicate', () => {
  assert.equal(enrollmentCoveredBy('Amex', [{ lastFour: '1005', name: 'Gold' }],
    'Chase', [{ lastFour: '1005', name: 'Gold' }]), false);
  assert.equal(enrollmentCoveredBy('Amex', [{ lastFour: '9999', name: 'Gold' }],
    'Amex', [{ lastFour: '1005', name: 'Gold' }]), false);
  assert.equal(enrollmentCoveredBy('Amex', [{ lastFour: '1005', name: null }],
    'Amex', [{ lastFour: '1005', name: 'Gold' }]), false);
  assert.equal(enrollmentCoveredBy('Amex', [], 'Amex', []), false);
});

// --- sync window / disappeared pending ----------------------------------

test('window: initial 90 days, later last-sync minus 10 day overlap', () => {
  const now = new Date('2027-01-01T12:00:00Z');
  assert.deepEqual(syncWindowStart(null, now), { startDate: '2026-10-03', initial: true });
  assert.deepEqual(syncWindowStart('2026-12-31T12:00:00Z', now),
    { startDate: '2026-12-21', initial: false });
});

test('disappeared: only complete fetch, old provisional, absent id', () => {
  const row = { external_id: 'teller:txn_9', date: '2026-12-20', state: 'provisional', excluded: false };
  const opts = { fetchComplete: true, windowStart: '2026-12-01', today: '2027-01-01' };
  assert.equal(disappearedPendingDecision(row, new Set(), opts), true);
  assert.equal(disappearedPendingDecision(row, new Set(['teller:txn_9']), opts), false);
  assert.equal(disappearedPendingDecision(row, new Set(), { ...opts, fetchComplete: false }), false);
  assert.equal(disappearedPendingDecision({ ...row, state: 'verified' }, new Set(), opts), false);
  assert.equal(disappearedPendingDecision({ ...row, date: '2026-12-31' }, new Set(), opts), false);
  assert.equal(disappearedPendingDecision({ ...row, date: '2026-11-15' }, new Set(), opts), false);
});

// --- webhook signature ----------------------------------------------------

const whSecret = 'whsec_test';
const whBody = JSON.stringify({ type: 'transactions.processed', payload: {} });
const whHeader = (t, secret = whSecret) =>
  `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${whBody}`).digest('hex')}`;

test('webhook: valid signature verifies; rotation list any-match', async () => {
  const now = 1_800_000_000;
  assert.equal((await verifyTellerWebhookSignature(whSecret, whHeader(now), whBody, now)).ok, true);
  const rotated = `${whHeader(now, 'old-secret')},v1=${createHmac('sha256', whSecret).update(`${now}.${whBody}`).digest('hex')}`;
  assert.equal((await verifyTellerWebhookSignature(whSecret, rotated, whBody, now)).ok, true);
});

test('webhook: stale (>3min), tampered body, wrong secret, malformed all reject', async () => {
  const now = 1_800_000_000;
  assert.equal((await verifyTellerWebhookSignature(whSecret, whHeader(now - 181), whBody, now)).reason, 'stale-timestamp');
  assert.equal((await verifyTellerWebhookSignature(whSecret, whHeader(now), whBody + ' ', now)).ok, false);
  assert.equal((await verifyTellerWebhookSignature('other', whHeader(now), whBody, now)).ok, false);
  assert.equal((await verifyTellerWebhookSignature(whSecret, 'garbage', whBody, now)).reason, 'malformed-header');
  assert.equal((await verifyTellerWebhookSignature('', whHeader(now), whBody, now)).ok, false);
});

test('webhook header parse keeps every v1', () => {
  assert.deepEqual(parseTellerSignatureHeader('t=123,v1=aa,v1=bb'),
    { t: '123', v1: ['aa', 'bb'] });
});

// --- enrollment signature -------------------------------------------------

test('enrollment: Ed25519 over nonce.token.user.enrollment.env verifies (PEM + raw b64 key)', async () => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const message = 'nonce123.token_abc.usr_1.enr_1.sandbox';
  const sig = sign(null, Buffer.from(message), privateKey).toString('base64');
  const pem = publicKey.export({ type: 'spki', format: 'pem' }).toString();
  const rawB64 = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
  const base = {
    signatures: [sig], nonce: 'nonce123', accessToken: 'token_abc',
    userId: 'usr_1', enrollmentId: 'enr_1', environment: 'sandbox',
  };
  assert.equal(await verifyEnrollmentSignatures({ ...base, publicKey: pem }), true);
  assert.equal(await verifyEnrollmentSignatures({ ...base, publicKey: rawB64 }), true);
  // Tampered enrollment id must not verify.
  assert.equal(await verifyEnrollmentSignatures(
    { ...base, publicKey: pem, enrollmentId: 'enr_2' }), false);
  // Empty / garbage signature lists must not verify.
  assert.equal(await verifyEnrollmentSignatures({ ...base, publicKey: pem, signatures: [] }), false);
  assert.equal(await verifyEnrollmentSignatures({ ...base, publicKey: pem, signatures: ['!!!'] }), false);
});
