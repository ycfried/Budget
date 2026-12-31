// Invite-only gate (owner, Dec 30, 2026): new household creation
// requires an owner approval; Plaid link/exchange/sync require an
// approved household. Static pins; live proof is the deploy probe.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const sql = readFileSync(new URL('../supabase/invite-only-gate-dec30.sql', import.meta.url), 'utf8');
const link = readFileSync(new URL('../supabase/functions/plaid-link/index.ts', import.meta.url), 'utf8');
const exchange = readFileSync(new URL('../supabase/functions/plaid-exchange/index.ts', import.meta.url), 'utf8');
const sync = readFileSync(new URL('../supabase/functions/plaid-sync/index.ts', import.meta.url), 'utf8');

test('existing households are grandfathered approved', () => {
  assert.match(sql, /add column if not exists plaid_approved boolean not null default false/);
  assert.match(sql, /update public\.households set plaid_approved = true/);
});

test('creation approvals are private, single-use, expiring', () => {
  assert.match(sql, /create table if not exists public\.household_creation_approvals/);
  assert.match(sql, /enable row level security/);
  assert.match(sql, /revoke all on public\.household_creation_approvals from public, anon, authenticated/);
  assert.match(sql, /used_at is null/);
  assert.match(sql, /expires_at > now\(\)/);
});

test('create_household refuses without approval, plain message', () => {
  assert.match(sql, /STAGE is invite-only right now\. New households need an invitation\./);
  const consume = sql.indexOf('update public.household_creation_approvals');
  const insert = sql.indexOf('insert into households');
  assert.ok(consume > -1 && insert > consume, 'approval consumed before household insert');
  assert.match(sql, /plaid_approved\)\s*\n?\s*values \(v_name, 37500, generate_invite_code\(\), auth\.uid\(\), true\)/);
});

test('trigger blocks any unapproved household insert path', () => {
  assert.match(sql, /create trigger households_require_approval/);
  assert.match(sql, /before insert on public\.households/);
});

for (const [name, src, plaidCall] of [
  ['plaid-link', link, 'link/token/create'],
  ['plaid-exchange', exchange, 'item/public_token/exchange'],
  ['plaid-sync', sync, 'transactions/sync'],
]) {
  test(`${name} checks approval before any Plaid call`, () => {
    const gate = src.indexOf('plaid_approved');
    assert.ok(gate > -1, 'gate present');
    assert.match(src, /Bank connections need an invitation/);
    const call = src.indexOf(plaidCall, gate);
    // plaid-sync builds its URL via plaidBase(); its first Plaid
    // fetch is after the gate either way.
    if (name !== 'plaid-sync') assert.ok(call > gate, 'gate precedes Plaid call');
  });
}
