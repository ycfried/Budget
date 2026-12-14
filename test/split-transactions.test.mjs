// Split transactions (owner, Dec 1, 2026) — engine math + wiring pins.
//
// Contract: a purchase split between Spending and Tzedaka contributes
// only its Spending parts to week charges C; the Tzedaka parts count
// as gifts, never as spending. The parent row keeps its full amount
// and kind. Unsplit rows behave EXACTLY as before — every existing
// engine fixture still passes unchanged.
// The refund-review netting (pending nets nothing; decided 'spending'
// nets like an unlinked refund in the refund's dated week) lives in
// the compute-week / week-close walks, not in the engine, so it is
// pinned here by reading those files, not by engine arithmetic.

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  chargeContribution,
  hasSplit, splitParts, splitSpendingCents, splitTzedakaCents, splitExcludedCents,
  isExcludedFromMath,
} from '../engine.mjs';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const migration = read('../supabase/split-transactions.sql');
const computeWeekTs = read('../supabase/functions/compute-week/index.ts');
const weekCloseTs = read('../supabase/functions/week-close/index.ts');
const rootEngine = read('../engine.mjs');

const charge = (amountCents, extra = {}) => ({
  amount_cents: amountCents,
  kind: 'charge',
  state: 'verified',
  excluded: false,
  fund_allocation_cents: 0,
  ...extra,
});

// --- Engine: split parts -------------------------------------------------

test('split: a split purchase contributes only its Spending parts to C', () => {
  const t = charge(10000, {
    split_parts: [
      { destination: 'spending', amount_cents: 6000 },
      { destination: 'tzedaka', amount_cents: 4000 },
    ],
  });
  assert.equal(hasSplit(t), true);
  assert.equal(splitSpendingCents(t), 6000);
  assert.equal(splitTzedakaCents(t), 4000);
  assert.equal(chargeContribution(t), 6000);
});

test('split: three-way split — excluded part counts nowhere (Dec 14)', () => {
  const t = charge(10000, {
    split_parts: [
      { destination: 'spending', amount_cents: 5000 },
      { destination: 'tzedaka', amount_cents: 3000 },
      { destination: 'excluded', amount_cents: 2000 },
    ],
  });
  assert.equal(splitSpendingCents(t), 5000);
  assert.equal(splitTzedakaCents(t), 3000);
  assert.equal(splitExcludedCents(t), 2000);
  assert.equal(chargeContribution(t), 5000);
  // Spending + excluded only, and tzedaka + excluded only.
  const a = charge(8000, { split_parts: [
    { destination: 'spending', amount_cents: 6000 },
    { destination: 'excluded', amount_cents: 2000 },
  ]});
  assert.equal(chargeContribution(a), 6000);
  assert.equal(splitTzedakaCents(a), 0);
  const b = charge(8000, { split_parts: [
    { destination: 'tzedaka', amount_cents: 6000 },
    { destination: 'excluded', amount_cents: 2000 },
  ]});
  assert.equal(chargeContribution(b), 0);
  assert.equal(splitTzedakaCents(b), 6000);
});

test('split: an all-Tzedaka split contributes 0 to C', () => {
  const t = charge(5000, {
    split_parts: [{ destination: 'tzedaka', amount_cents: 5000 }],
  });
  assert.equal(chargeContribution(t), 0);
  assert.equal(splitSpendingCents(t), 0);
  assert.equal(splitTzedakaCents(t), 5000);
});

test('split: an all-Spending split contributes its full amount to C', () => {
  const t = charge(7500, {
    split_parts: [{ destination: 'spending', amount_cents: 7500 }],
  });
  assert.equal(chargeContribution(t), 7500);
});

test('split: unsplit rows behave exactly as before', () => {
  assert.equal(hasSplit(charge(10000)), false);
  assert.deepEqual(splitParts(charge(10000)), []);
  assert.equal(splitSpendingCents(charge(10000)), 0);
  assert.equal(chargeContribution(charge(10000)), 10000);
  // Fund allocation still nets the unsplit way.
  assert.equal(chargeContribution(charge(10000, { fund_allocation_cents: 3000 })), 7000);
  // Excluded / reversed / event-fund rows still contribute 0,
  // split or not.
  assert.equal(chargeContribution(charge(10000, { excluded: true })), 0);
  assert.equal(chargeContribution(charge(10000, { state: 'reversed' })), 0);
  assert.equal(chargeContribution(charge(10000, { event_fund_id: '00000000-0000-0000-0000-000000000000' })), 0);
  // Non-charge kinds still contribute 0.
  assert.equal(chargeContribution({ ...charge(10000), kind: 'charity' }), 0);
  assert.equal(chargeContribution({ ...charge(10000), kind: 'income' }), 0);
});

test('split: helpers exist in every engine.mjs copy', () => {
  for (const copy of ['compute-week', 'week-close', '_shared']) {
    const other = read(`../supabase/functions/${copy}/engine.mjs`);
    assert.equal(other, rootEngine, `${copy}/engine.mjs must be byte-identical to root engine.mjs`);
    assert.ok(other.includes('export function hasSplit'), `${copy}/engine.mjs must export hasSplit`);
    assert.ok(other.includes('export function splitSpendingCents'), `${copy}/engine.mjs must export splitSpendingCents`);
    assert.ok(other.includes('export function splitTzedakaCents'), `${copy}/engine.mjs must export splitTzedakaCents`);
    assert.ok(other.includes('export function splitExcludedCents'), `${copy}/engine.mjs must export splitExcludedCents`);
  }
});

// --- Migration: tables, RPCs, trigger ------------------------------------

test('split: migration creates both tables with the contract shape', () => {
  assert.ok(migration.includes('create table if not exists public.split_allocations'), 'split_allocations table');
  assert.ok(migration.includes("check (destination in ('spending', 'tzedaka', 'excluded'))"), 'destination check incl. excluded (Dec 14)');
  assert.ok(migration.includes('check (amount_cents > 0)'), 'positive-amount check');
  assert.ok(migration.includes('unique (transaction_id, destination)'), 'one part per destination');
  assert.ok(migration.includes('create table if not exists public.split_refund_review_items'), 'review table');
  assert.ok(migration.includes("check (status in ('pending', 'decided', 'dismissed'))"), 'status check');
  assert.ok(migration.includes('split_refund_review_items_open_unique'), 'one open item per refund');
  assert.ok(migration.includes('members read own split allocations'), 'allocations RLS');
  assert.ok(migration.includes('members read own split refund review items'), 'review RLS');
});

test('split: migration defines the three RPCs with the contract signatures', () => {
  assert.ok(migration.includes('function public.set_transaction_split(p_transaction_id uuid, p_parts jsonb)'), 'set_transaction_split');
  assert.ok(migration.includes('function public.get_transaction_split(p_transaction_id uuid)'), 'get_transaction_split');
  // R-P8 (Dec 3, 2026, PR #154): decide_split_refund_review was
  // reformatted to uppercase CREATE OR REPLACE FUNCTION + $function$
  // when it went admin-only — match case-insensitively so the pin
  // guards the signature, not the casing.
  assert.match(migration, /function public\.decide_split_refund_review\(p_review_item_id uuid, p_destination text\)/i, 'decide_split_refund_review');
  assert.ok(migration.includes("where household_id = v_item.household_id and user_id = auth.uid() and role = 'admin'"), 'decide is admin-only (R-P8)');
  assert.ok(migration.includes('security definer'), 'SECURITY DEFINER RPCs');
  assert.ok(migration.includes("grant execute on function public.set_transaction_split(uuid, jsonb) to authenticated"), 'set grant');
  assert.ok(migration.includes("grant execute on function public.get_transaction_split(uuid) to authenticated"), 'get grant');
  assert.ok(migration.includes("grant execute on function public.decide_split_refund_review(uuid, text) to authenticated"), 'decide grant');
});

test('split: set_transaction_split validates the contract rules', () => {
  assert.ok(migration.includes("if v_tx.kind <> 'charge' then raise exception 'only a spending charge can be split'"), 'charge-only');
  assert.ok(migration.includes('split parts sum to'), 'exact-sum check');
  assert.ok(migration.includes('duplicate split destination'), 'one part per destination');
  assert.ok(migration.includes('this split has decided refund reviews and cannot be changed'), 'decided lock');
  assert.ok(migration.includes('a linked refund already restored a week'), 'restoration guard');
  assert.ok(migration.includes('a linked refund has a held amount'), 'held guard');
  assert.ok(migration.includes('a fund-covered charge cannot be split'), 'fund guard');
  assert.ok(migration.includes('a charge on an event fund cannot be split'), 'event-fund guard');
});

test('split: refund flagging is a trigger on transactions, covering every link path', () => {
  assert.ok(migration.includes('create trigger flag_split_refund_on_link'), 'link trigger');
  assert.ok(migration.includes('after insert or update on public.transactions'), 'insert-or-update trigger');
  assert.ok(migration.includes("NEW.kind = 'refund' and NEW.original_purchase_id is not null"), 'refund-link trigger condition');
  assert.ok(migration.includes('exists (select 1 from public.split_allocations'), 'split check in trigger');
});

// --- Edge functions: split-aware walks -----------------------------------

test('split: compute-week fetches allocations + reviews and skips split purchases in the linked walk', () => {
  assert.ok(computeWeekTs.includes("from('split_allocations')"), 'compute-week reads allocations');
  assert.ok(computeWeekTs.includes("from('split_refund_review_items')"), 'compute-week reads review items');
  assert.ok(computeWeekTs.includes('hasSplit'), 'compute-week uses hasSplit');
  assert.ok(computeWeekTs.includes('decidedSplitRefund.has(t.id)'), 'decided spending refunds join the unlinked walk');
  assert.ok(computeWeekTs.includes('if (linkedPurchase && hasSplit(linkedPurchase)) continue'), 'linked walk skips split purchases');
  assert.ok(computeWeekTs.includes('chargeContribution(t), 0);') || computeWeekTs.includes('.reduce((s: number, t: any) => s + chargeContribution(t), 0)'), 'late charges are split-aware');
});

test('split: week-close mirrors compute-week and skips split purchases in restoration', () => {
  assert.ok(weekCloseTs.includes("from('split_allocations')"), 'week-close reads allocations');
  assert.ok(weekCloseTs.includes("from('split_refund_review_items')"), 'week-close reads review items');
  assert.ok(weekCloseTs.includes('hasSplit'), 'week-close uses hasSplit');
  assert.ok(weekCloseTs.includes('decidedSplitRefund.has(t.id)'), 'decided spending refunds join the unlinked walk');
  assert.ok(weekCloseTs.includes('if (linkedPurchase && hasSplit(linkedPurchase)) continue'), 'linked walk skips split purchases');
  assert.ok(weekCloseTs.includes('purchase has a split — linked refunds are held for split-refund review'), 'restoration skips split purchases');
  // E-F5 (Dec 3, 2026): the blanket skip is gone — a refund DECIDED to
  // spending whose week is LOCKED restores here against the purchase's
  // Spending part only; pending / decided-to-tzedaka / open-week
  // decided-spending refunds still skip (open-week ones already netted
  // via the open-week walk).
  assert.ok(weekCloseTs.includes("decidedSplitRefund.get(refund.id) !== 'spending'"), 'restoration skips non-spending reviewed refunds');
  assert.ok(weekCloseTs.includes("!isWeekLocked(weekStartOf(refund.date), currentWeekStart)"), 'restoration skips open-week reviewed refunds');
  assert.ok(weekCloseTs.includes('splitLockedSpending'), 'restoration proceeds for locked-week decided-spending split refunds');
  assert.ok(weekCloseTs.includes('.reduce((s: number, t: any) => s + chargeContribution(t), 0)'), 'late charges are split-aware');
});
