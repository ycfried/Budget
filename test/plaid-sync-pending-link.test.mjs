// plaid-sync pending→posted link fix (Dec 1, 2026 — Croustille).
// Run with: node --test test/plaid-sync-pending-link.test.mjs
//
// The live case: 2 real Croustille charges ($7.90 + $19.28) arrived
// as 4 rows. Plaid sent each charge twice — pending Nov 17
// (provisional) and posted Nov 22 (verified) — with NO
// pending_transaction_id on the posted txs and the pending ids
// never reported in removed[]. The posted txs therefore missed
// every existing link path: step 2 needs the pending id, and step
// 3c hashes the DATE — the pending row is dated Nov 17, the posted
// tx Nov 22, so the hashes never match. Both copies counted
// ($54.36 shown for $27.18 real) until the owner tapped Same
// Purchase on both Review pairs.
//
// Rules pinned here:
//   * a posted tx carrying authorized_date claims its pending row
//     by the authorized-date hash (same merchant + amount + card +
//     PURCHASE date) — provisional only, never verified;
//   * a posted tx with neither a pending link nor an authorized
//     date claims the earliest provisional Plaid row with the same
//     merchant + amount + card suffix dated no more than 7 days
//     before the posted date (window claim) — provisional only,
//     never verified, never excluded, never a row dated after the
//     posted tx;
//   * a genuinely new charge with no provisional predecessor in
//     the window still inserts its own row (two identical real
//     purchases still coexist — the claim consumes one provisional
//     row; the second posted tx finds the next one or inserts);
//   * a hash/window claim stores the claimed row's own external_id
//     (the pending Plaid id) as plaid_pending_transaction_id, so
//     the link is auditable — never on an email row (its
//     external_id is an alert id) and never on a verified row
//     (its external_id is its own posted id);
//   * removed[] matching compares PURCHASE dates (authorized_date
//     when present, else the arrival's date) and the recent-window
//     replacement search takes a replacement dated up to 7 days
//     after the removed row's purchase date — a posted replacement
//     is no longer missed just because its posting date differs.
//
// Pure-function tests (decideRemovedRow / pickPlaidWindowClaim /
// buildBankClaimUpdate, imported from _shared/canonical.ts — Node
// type-strips .ts) plus source assertions on plaid-sync/index.ts,
// which cannot execute under Node (it calls Deno.serve at import).
// The live pass (real upsertPlaidTx against Proof Household 2 with
// synthetic pending→posted payloads) runs in the PR harness
// (/tmp/plaid-link-harness) — these tests prove the code, the
// harness proves the DB.

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  buildBankClaimUpdate,
  decideRemovedRow,
  pickPlaidWindowClaim,
  PLAID_PENDING_POST_WINDOW_DAYS,
} from '../supabase/functions/_shared/canonical.ts';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const plaidSync = read('../supabase/functions/plaid-sync/index.ts');

const provisionalRow = (over = {}) => ({
  id: 'prov-1',
  source: 'plaid',
  state: 'provisional',
  excluded: false,
  date: '2026-11-17',
  ...over,
});

const removedRow = (over = {}) => ({
  state: 'verified',
  excluded: false,
  merchant: 'CROUSTILLE',
  date: '2026-11-17',
  amount_cents: 1928,
  card_suffix: '1005',
  external_id: 'tx-pending-1',
  plaid_transaction_id: 'tx-pending-1',
  plaid_pending_transaction_id: null,
  ...over,
});

const postedArrival = (over = {}) => ({
  merchant: 'CROUSTILLE',
  date: '2026-11-22',
  amount_cents: 1928,
  card_suffix: '1005',
  external_id: 'tx-posted-9',
  state: 'verified',
  rowId: 'row-posted-9',
  pending_transaction_id: null,
  authorized_date: null,
  ...over,
});

// --- 1. Window claim (pickPlaidWindowClaim) -----------------------------

test('window: claims the earliest provisional Plaid row dated 5 days before the posted tx (Croustille)', () => {
  assert.equal(PLAID_PENDING_POST_WINDOW_DAYS, 7);
  const first = provisionalRow({ id: 'prov-1', date: '2026-11-17' });
  const second = provisionalRow({ id: 'prov-2', date: '2026-11-18' });
  assert.equal(pickPlaidWindowClaim([first, second], '2026-11-22'), first);
  assert.equal(pickPlaidWindowClaim([second, first], '2026-11-22'), second);
});

test('window: boundary — exactly 7 days before claims, 8 days does not', () => {
  assert.equal(
    pickPlaidWindowClaim([provisionalRow({ date: '2026-11-15' })], '2026-11-22')?.id,
    'prov-1',
  );
  assert.equal(pickPlaidWindowClaim([provisionalRow({ date: '2026-11-14' })], '2026-11-22'), null);
});

test('window: a pending row dated AFTER the posted tx is a later purchase, never a predecessor', () => {
  assert.equal(pickPlaidWindowClaim([provisionalRow({ date: '2026-11-23' })], '2026-11-22'), null);
});

test('window: never claims a verified row (identical real purchases coexist)', () => {
  const verified = provisionalRow({ id: 'ver-1', state: 'verified' });
  assert.equal(pickPlaidWindowClaim([verified], '2026-11-22'), null);
  const provisional = provisionalRow({ id: 'prov-1' });
  assert.equal(pickPlaidWindowClaim([verified, provisional], '2026-11-22'), provisional);
});

test('window: never claims an excluded or non-Plaid row', () => {
  assert.equal(
    pickPlaidWindowClaim([provisionalRow({ excluded: true })], '2026-11-22'),
    null,
  );
  assert.equal(
    pickPlaidWindowClaim([provisionalRow({ source: 'amex_alert' })], '2026-11-22'),
    null,
  );
  assert.equal(pickPlaidWindowClaim([], '2026-11-22'), null);
  assert.equal(pickPlaidWindowClaim([provisionalRow()], 'not-a-date'), null);
});

// --- 2. removed[] purchase-date matching (decideRemovedRow) -------------

test('removed: posted replacement dated Nov 22 with authorized_date Nov 17 LINKS the Nov 17 row', () => {
  const d = decideRemovedRow(removedRow(), [postedArrival({ authorized_date: '2026-11-17' })]);
  assert.equal(d.action, 'link');
  assert.equal(d.reason, 'replacement-same-merchant-amount-date-card');
  assert.equal(d.replacement.external_id, 'tx-posted-9');
  assert.equal(d.replacement.state, 'verified');
  assert.equal(d.replacement.rowId, 'row-posted-9');
});

test('removed: same replacement WITHOUT authorized_date still excludes (old behaviour kept)', () => {
  const d = decideRemovedRow(removedRow(), [postedArrival()]);
  assert.equal(d.action, 'exclude');
  assert.equal(d.reason, 'verified-reversal');
});

test('removed: provisional row with an authorized-date replacement LINKS (it posted under a new id)', () => {
  const d = decideRemovedRow(removedRow({ state: 'provisional' }), [
    postedArrival({ authorized_date: '2026-11-17' }),
  ]);
  assert.equal(d.action, 'link');
});

test('removed: re-issue signal counts across dates when authorized_date matches', () => {
  const d = decideRemovedRow(removedRow(), [
    postedArrival({ card_suffix: '2005', authorized_date: '2026-11-17' }),
  ]);
  assert.equal(d.action, 'leave');
  assert.equal(d.reason, 'reissue-same-merchant-amount-date');
});

test('removed: pending-link signal counts across dates when authorized_date matches', () => {
  const d = decideRemovedRow(removedRow(), [
    postedArrival({
      merchant: 'WHOLE FOODS',
      pending_transaction_id: 'tx-pending-1',
      authorized_date: '2026-11-17',
    }),
  ]);
  assert.equal(d.action, 'leave');
  assert.equal(d.reason, 'reissue-pending-link');
});

test('removed: a malformed authorized_date falls back to the arrival date', () => {
  const d = decideRemovedRow(removedRow(), [postedArrival({ authorized_date: 'garbage' })]);
  assert.equal(d.action, 'exclude');
  assert.equal(d.reason, 'verified-reversal');
});

// --- 3. Link persistence (buildBankClaimUpdate) --------------------------

const claimIncoming = (over = {}) => ({
  merchant: 'CROUSTILLE',
  amountCents: 1928,
  cardSuffix: '1005',
  txId: 'tx-posted-9',
  pendingTxId: null,
  date: '2026-11-22',
  state: 'verified',
  hash: 'hash-posted',
  ...over,
});

test('link: hash/window claim stores the pending row’s own id as plaid_pending_transaction_id', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'provisional', excluded: false, date: '2026-11-17', external_id: 'tx-pending-1' },
    claimIncoming(),
  );
  assert.equal(update.plaid_pending_transaction_id, 'tx-pending-1');
  // The claim keeps the pending date and moves the state to verified.
  assert.equal(update.date, undefined);
  assert.equal(update.state, 'verified');
});

test('link: a step-2 claim (pendingTxId sent by Plaid) keeps Plaid’s id, not the row’s', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'provisional', excluded: false, date: '2026-11-17', external_id: 'tx-pending-1' },
    claimIncoming({ pendingTxId: 'tx-pending-1' }),
  );
  assert.equal(update.plaid_pending_transaction_id, 'tx-pending-1');
});

test('link: an email row claim never stores its alert id as a Plaid pending id', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'amex_alert', state: 'provisional', excluded: false, date: '2026-11-17', external_id: 'alert-msg-1' },
    claimIncoming(),
  );
  assert.equal('plaid_pending_transaction_id' in update, false);
});

test('link: a verified row re-delivery never stores its own id as its pending id', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'verified', excluded: false, date: '2026-11-22', external_id: 'tx-posted-9' },
    claimIncoming(),
  );
  assert.equal('plaid_pending_transaction_id' in update, false);
});

test('link: a pending re-delivery (not a posting) stores no link', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'provisional', excluded: false, date: '2026-11-17', external_id: 'tx-pending-1' },
    claimIncoming({ state: 'provisional', txId: 'tx-pending-1' }),
  );
  assert.equal('plaid_pending_transaction_id' in update, false);
});

// --- 4. Caller wiring (source assertions on plaid-sync/index.ts) --------

test('wiring: upsert imports the window claim + window constant + date helper', () => {
  assert.match(plaidSync, /pickPlaidWindowClaim/);
  assert.match(plaidSync, /PLAID_PENDING_POST_WINDOW_DAYS/);
  assert.match(plaidSync, /addDaysToDate/);
});

test('wiring: step 3d recomputes the hash with authorized_date and claims by it', () => {
  assert.match(plaidSync, /authorizedDate/);
  assert.match(plaidSync, /canonicalHash\(displayMerchant, authorizedDate, signed, suffix\)/);
  assert.match(plaidSync, /\.eq\('dedupe_hash', authorizedHash\)/);
});

test('wiring: step 3e queries provisional Plaid rows in the 7-day window and claims the earliest', () => {
  assert.match(plaidSync, /pickPlaidWindowClaim\(data \?\? \[\], date\)/);
  assert.match(plaidSync, /gte\('date', addDaysToDate\(date, -PLAID_PENDING_POST_WINDOW_DAYS\)\)\.lte\('date', date\)/);
  assert.match(plaidSync, /\.eq\('merchant', displayMerchant\)\.eq\('amount_cents', signed\)\.eq\('card_suffix', suffix\)/);
  assert.match(plaidSync, /if \(!existing && state === 'verified'\)/);
});

test('wiring: upsert lookups fetch external_id (the pending id for the stored link)', () => {
  const selects = plaidSync.match(/select\('id,state,excluded,source,kind,date,external_id'\)/g) ?? [];
  assert.equal(selects.length, 8, 'eight upsert lookups (7 match steps + race re-select) fetch external_id');
});

test('wiring: sync arrivals carry authorized_date for the removed[] matcher', () => {
  assert.match(plaidSync, /authorized_date: \/\^\\d\{4\}-\\d\{2\}-\\d\{2\}\$\/\.test\(arrivalAuthDate\) \? arrivalAuthDate : null/);
});

test('wiring: recent-window replacement search takes a 7-day date window, not an exact date', () => {
  assert.match(plaidSync, /gte\('date', row\.date\)\.lte\('date', addDaysToDate\(row\.date, PLAID_PENDING_POST_WINDOW_DAYS\)\)/);
  assert.doesNotMatch(plaidSync, /\.eq\('merchant', row\.merchant\)\.eq\('date', row\.date\)/);
});
