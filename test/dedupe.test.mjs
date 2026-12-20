// Lookalike (duplicate-candidate) helper tests — run with:
//   node --test test/dedupe.test.mjs
// Pure helpers plus a fake-database test of flagLookalikes (no network,
// no real database). The helpers live in
// supabase/functions/_shared/canonical.ts and are imported directly
// (Node type-strips .ts); plaid-sync, gmail-poll and ingest-amex-alert
// ship identical copies, so the tested code IS the deployed code.
// Spec: Nov 3 Amazon case — a lookalike is same date + amount +
// suffix + related merchant names. Lookalikes NEVER auto-merge; they
// are flagged for admin review. Two real identical purchases must
// never be collapsed by similarity alone — but since the Nov 29 owner
// rule, two identical charges (same merchant, same amount, same card)
// ARE flagged for review even when same-source or on different days
// (flagLookalikes pass 3, 'identical-charge'): flagging is review,
// not merging, and never auto-resolves.

import test from 'node:test';
import assert from 'node:assert/strict';
import {
  amountChangedPlausible,
  buildBankClaimUpdate,
  canonicalHash,
  flagLookalikes,
  merchantsRelated,
  pickCanonicalPair,
} from '../supabase/functions/_shared/canonical.ts';

// --- merchantsRelated: the Amazon case -------------------------------

test('related: AMAZON is related to AMAZON MARKEPLACE NA PA (Nov 3 case)', () => {
  assert.equal(merchantsRelated('AMAZON', 'AMAZON MARKEPLACE NA PA'), true);
  assert.equal(merchantsRelated('AMAZON MARKEPLACE NA PA', 'AMAZON'), true);
});

test('related: identical names are not lookalikes (hash handles them)', () => {
  assert.equal(merchantsRelated('COLEL CHABAD', 'COLEL CHABAD'), false);
});

test('related: different merchants are not related', () => {
  assert.equal(merchantsRelated('KEREN HATZEDAKA', 'TOIREMORG CHARITY'), false);
  assert.equal(merchantsRelated('KEREN HATZEDAKA', 'COLEL CHABAD'), false);
});

test('related: short names do not relate (avoid single-letter flags)', () => {
  assert.equal(merchantsRelated('A', 'AMAZON'), false);
});

test('related: case and spacing do not matter', () => {
  assert.equal(merchantsRelated('amazon  ', 'Amazon Markeplace   NA PA'), true);
});

// --- hash proof: the two Amazon spellings hash differently -----------

test('hash: the two Amazon spellings produce different hashes (the bug mechanism)', async () => {
  const h1 = await canonicalHash('AMAZON MARKEPLACE NA PA', '2026-11-02', 1059, '1005');
  const h2 = await canonicalHash('AMAZON', '2026-11-02', 1059, '1005');
  assert.notEqual(h1, h2);
});

// --- pickCanonicalPair -------------------------------------------------

test('canonical: Plaid row wins over email row either order', () => {
  const plaid = { id: 'p', merchant: 'AMAZON', source: 'plaid', created_at: '2026-11-02T20:00:00Z' };
  const email = { id: 'e', merchant: 'AMAZON MARKEPLACE NA PA', source: 'amex_alert', created_at: '2026-11-02T18:00:00Z' };
  assert.deepEqual(pickCanonicalPair(email, plaid).map((r) => r.id), ['p', 'e']);
  assert.deepEqual(pickCanonicalPair(plaid, email).map((r) => r.id), ['p', 'e']);
});

test('canonical: without Plaid, earlier row wins', () => {
  const early = { id: 'a', merchant: 'X', source: 'amex_alert', created_at: '2026-11-02T18:00:00Z' };
  const late = { id: 'b', merchant: 'X', source: 'amex_alert', created_at: '2026-11-02T19:00:00Z' };
  assert.deepEqual(pickCanonicalPair(late, early).map((r) => r.id), ['a', 'b']);
  assert.deepEqual(pickCanonicalPair(early, late).map((r) => r.id), ['a', 'b']);
});

// --- flagLookalikes with a fake database -------------------------------
// Supports only the exact chains flagLookalikes uses. Filters apply
// literally; the candidate check ignores its .or() and returns the
// first canned candidate row (or null).

function fakeDb({ txRows, candRows = [], aliasRows = [], inserted }) {
  return {
    from(table) {
      const chain = {
        _filters: [],
        select() { return chain; },
        eq(k, v) { chain._filters.push([k, v]); return chain; },
        neq(k, v) { chain._filters.push([`!${k}`, v]); return chain; },
        gte(k, v) { chain._filters.push([`>=${k}`, v]); return chain; },
        lte(k, v) { chain._filters.push([`<=${k}`, v]); return chain; },
        or() { return chain; },
        order() { return chain; },
        limit() { return chain; },
        maybeSingle() { return chain._exec(); },
        insert(row) { inserted.push({ table, row }); return Promise.resolve({ error: null }); },
        then(res, rej) { return chain._exec().then(res, rej); },
      };
      chain._exec = () => {
        if (table === 'transactions') {
          const rows = txRows.filter((r) => chain._filters.every(([k, v]) => {
            if (k.startsWith('!')) return r[k.slice(1)] !== v;
            if (k.startsWith('>=')) return String(r[k.slice(2)] ?? '') >= v;
            if (k.startsWith('<=')) return String(r[k.slice(2)] ?? '') <= v;
            return r[k] === v;
          }));
          return Promise.resolve({ data: rows });
        }
        if (table === 'merchant_aliases') return Promise.resolve({ data: aliasRows });
        if (table === 'duplicate_candidates') {
          // A candidate inserted earlier in this call (pass 1) is
          // visible to a later prior-check (pass 2/3), as in the real
          // database — otherwise a pair flagged in pass 1 would be
          // flagged a second time in a later pass of the same call.
          const insertedCand = inserted.filter((i) => i.table === 'duplicate_candidates');
          return Promise.resolve({ data: insertedCand.length ? insertedCand[0].row : (candRows.length ? candRows[0] : null) });
        }
        return Promise.resolve({ data: null });
      };
      return chain;
    },
  };
}

const HH = 'household-1';

test('flag: Amazon pair flags once, Plaid canonical, email duplicate', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'email-row', household_id: HH, date: '2026-11-02', merchant: 'AMAZON MARKEPLACE NA PA',
      amount_cents: 1059, card_suffix: '1005', source: 'amex_alert', created_at: '2026-11-02T18:00:00Z',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'plaid-row', merchant: 'AMAZON', date: '2026-11-02', amount_cents: 1059,
    card_suffix: '1005', source: 'plaid', created_at: '2026-11-02T20:00:00Z',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].table, 'duplicate_candidates');
  assert.equal(inserted[0].row.canonical_transaction_id, 'plaid-row');
  assert.equal(inserted[0].row.duplicate_transaction_id, 'email-row');
});

test('flag: unrelated merchants do not flag', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'keren', household_id: HH, date: '2026-11-03', merchant: 'KEREN HATZEDAKA',
      amount_cents: 200, card_suffix: '1005', source: 'plaid',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'toiremorg', merchant: 'TOIREMORG CHARITY', date: '2026-11-03', amount_cents: 200,
    card_suffix: '1005', source: 'plaid',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: identical same-source same-date charges DO flag now (owner Nov 29: identical charges get flagged)', async () => {
  // SUPERSEDED Nov 29, 2026: this test used to assert that identical
  // same-source rows never flag ("two real identical purchases stay
  // separate"). The owner's Nov 29 rule reverses the flagging half
  // only: two identical charges (same merchant, same amount, same
  // card) are flagged for review — never auto-merged, never
  // auto-resolved. The $9.53 pair is exactly this shape: two Plaid
  // rows, same date, same amount, same merchant.
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'keren-1', household_id: HH, date: '2026-11-03', merchant: 'KEREN HATZEDAKA',
      amount_cents: 200, card_suffix: '1005', source: 'plaid',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'keren-2', merchant: 'KEREN HATZEDAKA', date: '2026-11-03', amount_cents: 200,
    card_suffix: '1005', source: 'plaid',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].row.reason, 'identical-charge');
});

test('flag: excluded rows are never flagged', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'old', household_id: HH, date: '2026-11-02', merchant: 'AMAZON MARKEPLACE NA PA',
      amount_cents: 1059, card_suffix: '1005', source: 'amex_alert', excluded: true,
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'new', merchant: 'AMAZON', date: '2026-11-02', amount_cents: 1059,
    card_suffix: '1005', source: 'plaid',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: a pair with an existing candidate is never re-flagged', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'email-row', household_id: HH, date: '2026-11-02', merchant: 'AMAZON MARKEPLACE NA PA',
      amount_cents: 1059, card_suffix: '1005', source: 'amex_alert',
    }],
    candRows: [{ id: 'cand-1' }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'plaid-row', merchant: 'AMAZON', date: '2026-11-02', amount_cents: 1059,
    card_suffix: '1005', source: 'plaid',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: a confirmed alias extends detection beyond substrings', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'old', household_id: HH, date: '2026-11-02', merchant: 'AMZN MKTP US',
      amount_cents: 1059, card_suffix: '1005', source: 'plaid',
    }],
    aliasRows: [{ name_a: 'AMZN MKTP US', name_b: 'AMAZON MARKEPLACE NA PA' }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'new', merchant: 'AMAZON MARKEPLACE NA PA', date: '2026-11-02', amount_cents: 1059,
    card_suffix: '1005', source: 'amex_alert',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
});

// --- flagLookalikes pass 3: the identical-charge rule (owner, Nov 29, 2026) ---
// Two identical charges (same merchant, same amount, same card) are
// flagged for review even when same-source or on different days.
// Flagging is review only; nothing auto-merges, nothing auto-resolves.

test('flag: the live $5.30 pair flags — two email alerts, different days', async () => {
  // Live shape: AMAZON $5.30, Nov 23 + Nov 24, both amex_alert,
  // same card 1005, different dedupe_hashes (different dates).
  // Passes 1–2 never see them (different dates); pass 3 must flag
  // with reason 'identical-charge', earlier row canonical.
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'email-1123', household_id: HH, date: '2026-11-23', merchant: 'AMAZON',
      amount_cents: 530, card_suffix: '1005', source: 'amex_alert', created_at: '2026-11-23T13:55:03Z',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'email-1124', merchant: 'AMAZON', date: '2026-11-24', amount_cents: 530,
    card_suffix: '1005', source: 'amex_alert', created_at: '2026-11-24T11:10:03Z',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].table, 'duplicate_candidates');
  assert.equal(inserted[0].row.reason, 'identical-charge');
  assert.equal(inserted[0].row.canonical_transaction_id, 'email-1123');
  assert.equal(inserted[0].row.duplicate_transaction_id, 'email-1124');
});

test('flag: two identical Plaid charges on different days flag', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'plaid-1', household_id: HH, date: '2026-11-25', merchant: 'AMAZON',
      amount_cents: 953, card_suffix: '1005', source: 'plaid', created_at: '2026-11-25T10:00:00Z',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'plaid-2', merchant: 'AMAZON', date: '2026-11-26', amount_cents: 953,
    card_suffix: '1005', source: 'plaid', created_at: '2026-11-26T10:00:00Z',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].row.reason, 'identical-charge');
});

test('flag: identical charges on DIFFERENT known cards do NOT flag', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'a', household_id: HH, date: '2026-11-23', merchant: 'AMAZON',
      amount_cents: 530, card_suffix: '1005', source: 'amex_alert',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'b', merchant: 'AMAZON', date: '2026-11-24', amount_cents: 530,
    card_suffix: '2005', source: 'amex_alert',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: identical charges more than 2 days apart do NOT flag (weekly recurring exempt, Dec 18, 2026)', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'a', household_id: HH, date: '2026-10-01', merchant: 'AMAZON',
      amount_cents: 530, card_suffix: '1005', source: 'amex_alert',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'b', merchant: 'AMAZON', date: '2026-11-24', amount_cents: 530,
    card_suffix: '1005', source: 'amex_alert',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: weekly identical Zelle 7 days apart does NOT flag (Avraham, Dec 18, 2026)', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'a', household_id: HH, date: '2026-12-11', merchant: 'AVRAHAM FRIEDMAN',
      amount_cents: -100000, card_suffix: '1636', source: 'plaid',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'b', merchant: 'AVRAHAM FRIEDMAN', date: '2026-12-18', amount_cents: -100000,
    card_suffix: '1636', source: 'plaid',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: same amount + card but a different merchant does NOT flag', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'a', household_id: HH, date: '2026-11-23', merchant: 'AMAZON',
      amount_cents: 530, card_suffix: '1005', source: 'amex_alert',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'b', merchant: 'WALMART', date: '2026-11-24', amount_cents: 530,
    card_suffix: '1005', source: 'amex_alert',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: TOIREMORG identical charges on different days are NEVER flagged', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'a', household_id: HH, date: '2026-11-23', merchant: 'TOIREMORG',
      amount_cents: 200, card_suffix: '1005', source: 'plaid',
    }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'b', merchant: 'TOIREMORG CHARITY', date: '2026-11-24', amount_cents: 200,
    card_suffix: '1005', source: 'amex_alert',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('flag: a dismissed identical-charge pair is NEVER re-flagged', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [{
      id: 'email-1123', household_id: HH, date: '2026-11-23', merchant: 'AMAZON',
      amount_cents: 530, card_suffix: '1005', source: 'amex_alert',
    }],
    candRows: [{ id: 'cand-1' }],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'email-1124', merchant: 'AMAZON', date: '2026-11-24', amount_cents: 530,
    card_suffix: '1005', source: 'amex_alert',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

// --- buildBankClaimUpdate: Plaid-over-email (owner, Nov 29, 2026) ------
// When a bank tx claims an earlier email-alert row, the surviving
// record becomes the BANK record. Preserved: the purchase (alert)
// date, kind (never in the update), and Trash state.

test('claim: email row claimed by a bank tx becomes the bank record', async () => {
  const hash = await canonicalHash('AMAZON', '2026-11-24', 530, '1005');
  const update = await buildBankClaimUpdate(
    { source: 'amex_alert', state: 'verified', excluded: false, date: '2026-11-24' },
    {
      merchant: 'AMAZON', amountCents: 530, cardSuffix: '1005',
      txId: 'plaid-tx-1', pendingTxId: null,
      date: '2026-11-26', state: 'verified', hash,
    },
  );
  assert.equal(update.source, 'plaid');
  assert.equal(update.external_id, 'plaid-tx-1');
  assert.equal(update.plaid_transaction_id, 'plaid-tx-1');
  // The purchase date is the ALERT date, not the bank's posting date.
  assert.equal(update.date, undefined);
  // The hash is recomputed from the preserved date.
  assert.equal(update.dedupe_hash, await canonicalHash('AMAZON', '2026-11-24', 530, '1005'));
  assert.equal(update.state, 'verified');
  assert.equal('kind' in update, false);
});

test('claim: a Plaid row claimed by re-delivery keeps its source and date rule', async () => {
  const hash = await canonicalHash('AMAZON', '2026-11-24', 530, '1005');
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'verified', excluded: false, date: '2026-11-24' },
    {
      merchant: 'AMAZON', amountCents: 530, cardSuffix: '1005',
      txId: 'plaid-tx-1', pendingTxId: null,
      date: '2026-11-24', state: 'verified', hash,
    },
  );
  assert.equal('source' in update, false);
  assert.equal(update.date, '2026-11-24');
  assert.equal(update.dedupe_hash, hash);
});

test('claim: provisional-to-verified keeps the pending date (Nordstrom rule)', async () => {
  const update = await buildBankClaimUpdate(
    { source: 'plaid', state: 'provisional', excluded: false, date: '2026-11-19' },
    {
      merchant: 'NORDSTROM', amountCents: 15897, cardSuffix: '1005',
      txId: 'plaid-tx-2', pendingTxId: 'plaid-pending-2',
      date: '2026-11-22', state: 'verified',
      hash: await canonicalHash('NORDSTROM', '2026-11-22', 15897, '1005'),
    },
  );
  assert.equal(update.date, undefined);
  assert.equal(update.dedupe_hash, await canonicalHash('NORDSTROM', '2026-11-19', 15897, '1005'));
  assert.equal(update.state, 'verified');
});

test('claim: a trashed row never has its state overwritten', async () => {
  const hash = await canonicalHash('AMAZON', '2026-11-24', 530, '1005');
  const update = await buildBankClaimUpdate(
    { source: 'amex_alert', state: 'excluded', excluded: true, date: '2026-11-24' },
    {
      merchant: 'AMAZON', amountCents: 530, cardSuffix: '1005',
      txId: 'plaid-tx-1', pendingTxId: null,
      date: '2026-11-26', state: 'verified', hash,
    },
  );
  // The bank facts still land (source + ids), but the Trash state stands.
  assert.equal(update.source, 'plaid');
  assert.equal(update.state, undefined);
});

// --- flagLookalikes pass 4: pending→posted amount-changed --------------
// Dec 6, 2026 MacKenzie-Childs case, narrowed Dec 14, 2026 after the
// WALMART spray: a posted $6.86 was flagged against five provisional
// WALMART rows ($1.00/$21.32/$22.14/$33.79/$61.70), all clearly
// different purchases. Pass 4 now requires amount plausibility
// (within 2x, same sign) AND exactly one plausible predecessor.

test('amountChangedPlausible: MacKenzie $233.69 -> $182.50 is plausible', () => {
  assert.equal(amountChangedPlausible(18250, 23369), true);
  assert.equal(amountChangedPlausible(23369, 18250), true);
});

test('amountChangedPlausible: WALMART $6.86 vs far amounts is NOT plausible', () => {
  for (const pending of [100, 2132, 2214, 3379, 6170]) {
    assert.equal(amountChangedPlausible(686, pending), false, `pending ${pending}`);
  }
  assert.equal(amountChangedPlausible(686, -686), false);
  assert.equal(amountChangedPlausible(0, 686), false);
});

const provisional = (id, merchant, amount, date = '2026-12-10') => ({
  id, household_id: HH, date, merchant, amount_cents: amount,
  card_suffix: '1636', source: 'plaid', state: 'provisional', excluded: false,
  created_at: `${date}T05:27:34Z`,
});

test('pass 4: the WALMART spray flags NOTHING (owner Dec 14)', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [
      provisional('w-100', 'WALMART', 100),
      provisional('w-2132', 'WALMART', 2132, '2026-12-08'),
      provisional('w-2214', 'WALMART', 2214),
      provisional('w-3379', 'WALMART', 3379),
      provisional('w-6170', 'WALMART', 6170),
    ],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'w-686', merchant: 'WALMART', date: '2026-12-10', amount_cents: 686,
    card_suffix: '1636', source: 'plaid', state: 'verified',
    created_at: '2026-12-11T05:49:04Z',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('pass 4: a single far-amount provisional does NOT flag', async () => {
  const inserted = [];
  const db = fakeDb({ txRows: [provisional('w-6170', 'WALMART', 6170)], inserted });
  const n = await flagLookalikes(db, HH, {
    id: 'w-686', merchant: 'WALMART', date: '2026-12-10', amount_cents: 686,
    card_suffix: '1636', source: 'plaid', state: 'verified',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('pass 4: MacKenzie-Childs single plausible predecessor still flags', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [provisional('mc-pending', 'MACKENZIE-CHILDS', 23369, '2026-12-04')],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'mc-posted', merchant: 'MC KENZIE', date: '2026-12-06', amount_cents: 18250,
    card_suffix: '1636', source: 'plaid', state: 'verified',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].row.reason, 'pending-posted-amount-changed');
  assert.equal(inserted[0].row.canonical_transaction_id, 'mc-posted');
  assert.equal(inserted[0].row.duplicate_transaction_id, 'mc-pending');
});

test('pass 4: two plausible predecessors flag NOTHING (ambiguous run of purchases)', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [
      provisional('mc-a', 'MACKENZIE-CHILDS', 23369, '2026-12-04'),
      provisional('mc-b', 'MACKENZIE-CHILDS', 19999, '2026-12-05'),
    ],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'mc-posted', merchant: 'MC KENZIE', date: '2026-12-06', amount_cents: 18250,
    card_suffix: '1636', source: 'plaid', state: 'verified',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

// --- flagLookalikes pass 4 sole-activity guard (owner, Dec 20, 2026) ---
// Posted WALMART $11.15 (Dec 19, verified, card 1636) was flagged
// against the sole plausible provisional WALMART $12.65 (Dec 17):
// unique within the 7-day predecessor window, but WALMART is in
// regular use on that card (live bank rows Dec 3/5/6/8/10), so a
// different-amount posted row is just the next purchase. The
// predecessor must now be the sole same-merchant bank activity on
// the card in the 30 days up to the posted date.

const verified = (id, merchant, amount, date) => ({
  id, household_id: HH, date, merchant, amount_cents: amount,
  card_suffix: '1636', source: 'plaid', state: 'verified', excluded: false,
  created_at: `${date}T05:27:34Z`,
});

test('pass 4: WALMART $11.15 vs sole plausible $12.65 flags NOTHING when merchant is in regular use (owner Dec 20)', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [
      provisional('w-1265', 'WALMART', 1265, '2026-12-17'),
      // Other live WALMART bank activity on 1636 inside 30 days,
      // outside the 7-day predecessor window / already verified:
      provisional('w-2132', 'WALMART', 2132, '2026-12-08'),
      verified('w-100', 'WALMART', 100, '2026-12-10'),
      verified('w-4251', 'WALMART', 4251, '2026-12-03'),
    ],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'w-1115', merchant: 'WALMART', date: '2026-12-19', amount_cents: 1115,
    card_suffix: '1636', source: 'plaid', state: 'verified',
    created_at: '2026-12-20T06:35:47Z',
  });
  assert.equal(n, 0);
  assert.equal(inserted.length, 0);
});

test('pass 4: sole-activity guard — other-merchant activity does not suppress the MacKenzie flag', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [
      provisional('mc-pending', 'MACKENZIE-CHILDS', 23369, '2026-12-01'),
      verified('other-1', 'WALMART', 4251, '2026-12-03'),
      verified('other-2', 'AMAZON', 1059, '2026-12-04'),
    ],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'mc-posted', merchant: 'MC KENZIE', date: '2026-12-05', amount_cents: 18250,
    card_suffix: '1636', source: 'plaid', state: 'verified',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
  assert.equal(inserted[0].row.reason, 'pending-posted-amount-changed');
});

test('pass 4: sole-activity guard — same-merchant activity over 30 days old does not suppress', async () => {
  const inserted = [];
  const db = fakeDb({
    txRows: [
      provisional('mc-pending', 'MACKENZIE-CHILDS', 23369, '2026-12-01'),
      verified('mc-old', 'MACKENZIE-CHILDS', 8999, '2026-10-20'),
    ],
    inserted,
  });
  const n = await flagLookalikes(db, HH, {
    id: 'mc-posted', merchant: 'MC KENZIE', date: '2026-12-05', amount_cents: 18250,
    card_suffix: '1636', source: 'plaid', state: 'verified',
  });
  assert.equal(n, 1);
  assert.equal(inserted.length, 1);
});
