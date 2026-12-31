// Household invitation codes (owner, Dec 30, 2026): invite-only,
// no IAP. Static pins; live proof is the deploy probe.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const sql = readFileSync(new URL('../supabase/household-invitation-codes-dec30.sql', import.meta.url), 'utf8');
const docs = readFileSync(new URL('../docs/INVITATION_CODES.md', import.meta.url), 'utf8');
const paid = readFileSync(new URL('../docs/PAID_HOUSEHOLD_CREATION_DESIGN.md', import.meta.url), 'utf8');

test('codes table is private, hash-only, single-use shaped', () => {
  assert.match(sql, /create table if not exists public\.household_invitation_codes/);
  assert.match(sql, /code_hash text not null unique/);
  assert.match(sql, /expires_at timestamptz not null default \(now\(\) \+ interval '30 days'\)/);
  assert.match(sql, /used_by uuid references auth\.users\(id\) on delete set null/);
  assert.match(sql, /used_household_id uuid references public\.households\(id\) on delete set null/);
  assert.match(sql, /alter table public\.household_invitation_codes enable row level security/);
  assert.match(sql, /revoke all on public\.household_invitation_codes from public, anon, authenticated/);
  assert.match(sql, /grant select, insert, update, delete on public\.household_invitation_codes to service_role/);
  assert.doesNotMatch(sql, /^\s+code text/m);
});

test('normalization ignores case, spaces and hyphens; sha256 hex hash', () => {
  assert.match(sql, /regexp_replace\(upper\(coalesce\(p_code, ''\)\), '\[\\s-\]', '', 'g'\)/);
  assert.match(sql, /encode\(sha256\(public\._normalize_invitation_code\(p_code\)::bytea\), 'hex'\)/);
});

test('generation: STAGE-XXXX-XXXX-XXXX, unambiguous, service_role only', () => {
  assert.match(sql, /'ABCDEFGHJKMNPQRSTUVWXYZ23456789'/);
  assert.match(sql, /'STAGE-' \|\| substr\(v_chars, 1, 4\)/);
  assert.match(sql, /extensions\.gen_random_bytes/);
  assert.match(sql, /create or replace function public\.generate_household_invitation_code\(\s*p_email text default null,\s*p_expires_days integer default 30,\s*p_note text default null\s*\)/);
  assert.match(sql, /revoke execute on function public\.generate_household_invitation_code\(text, integer, text\)\s*from public, anon, authenticated/);
  assert.match(sql, /grant execute on function public\.generate_household_invitation_code\(text, integer, text\)\s*to service_role/);
  // Hash inserted, plaintext only returned.
  assert.match(sql, /public\._invitation_code_hash\(v_code\)/);
  assert.match(sql, /return v_code;/);
});

test('revoke: service_role only, unused codes only', () => {
  assert.match(sql, /create or replace function public\.revoke_household_invitation_code\(p_code text\)\s*returns boolean/);
  assert.match(sql, /revoke execute on function public\.revoke_household_invitation_code\(text\)\s*from public, anon, authenticated/);
  assert.match(sql, /grant execute on function public\.revoke_household_invitation_code\(text\)\s*to service_role/);
});

test('create_household: optional code, old p_name-only call resolves', () => {
  assert.match(sql, /drop function if exists public\.create_household\(text\);/);
  assert.match(sql, /create or replace function public\.create_household\(\s*p_name text,\s*p_invitation_code text default null\s*\)/);
  assert.match(sql, /grant execute on function public\.create_household\(text, text\) to authenticated/);
  assert.match(sql, /revoke execute on function public\.create_household\(text, text\) from public, anon/);
});

test('exact plain errors, checked before any consumption', () => {
  for (const msg of [
    'That invitation code is not valid.',
    'That invitation code has already been used.',
    'That invitation code has expired.',
    'That invitation code is no longer active.',
    'That invitation code was issued for a different email.',
    'STAGE is invite-only. Enter an invitation code to create a household.',
  ]) {
    assert.ok(sql.includes(`raise exception '${msg}'`), msg);
    assert.ok(docs.includes(msg), `docs: ${msg}`);
  }
  const lock = sql.indexOf('for update;');
  const insert = sql.indexOf('insert into households');
  const consume = sql.indexOf('used_household_id = new_id');
  assert.ok(lock > -1 && insert > lock, 'code row locked before household insert');
  assert.ok(consume > insert, 'code consumed after household insert, same transaction');
  // Email approval only in the no-code branch.
  const approval = sql.indexOf('update public.household_creation_approvals');
  assert.ok(approval > sql.indexOf('else', lock), 'approval path is the else branch');
  assert.match(sql, /plaid_approved\)\s*\n?\s*values \(v_name, 37500, generate_invite_code\(\), auth\.uid\(\), true\)/);
});

test('docs: generation route, no public endpoint, reviewer code at submission', () => {
  assert.match(docs, /supabase_sql\.py/);
  assert.match(docs, /generate_household_invitation_code/);
  assert.match(docs, /no public endpoint/i);
  assert.match(docs, /reviewer code only at submission/i);
  assert.match(paid, /superseded/i);
  assert.match(paid, /no in-app purchase/i);
});
