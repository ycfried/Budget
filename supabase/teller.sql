-- Teller (teller.io) bank connections — PREPARED, NOT APPLIED.
-- Apply manually (Supabase SQL editor) before deploying the
-- teller-* Edge Functions. Idempotent: safe to re-run.
-- Owner setup steps: docs/TELLER.md. Nothing here creates a Teller
-- account, application, certificate, or secret.
--
-- Vault pattern mirrors plaid_items (03-plaid-vault.sql):
-- access_token_encrypted lives on the base table, which
-- authenticated cannot read at all; members read the
-- teller_enrollments_public view (explicit column list, membership
-- predicate, no ciphertext). Only service-role Edge Functions touch
-- the base tables.

-- ------------------------------------------------------------------
-- 0. Invite-only bank gate column.
-- Live since Dec 30, 2026 per the owner record, but absent from
-- this branch's SQL history, so it is created here if missing.
-- WARNING: if it does NOT already exist live, creating it defaults
-- every household to false and bank linking stops until the owner
-- approves households, e.g.:
--   update households set plaid_approved = true where id = '<uuid>';
-- Check first: select plaid_approved from households limit 1;
-- ------------------------------------------------------------------
alter table households
  add column if not exists plaid_approved boolean not null default false;

-- ------------------------------------------------------------------
-- 1. transactions.source must accept 'teller'. The live check list
-- has grown over time (csv/amex_alert/chase_alert/plaid/manual/
-- restored), so the existing values are read from the constraint
-- definition and preserved — this never narrows the list.
-- ------------------------------------------------------------------
do $$
declare
  v_def text;
  v_values text[];
begin
  select pg_get_constraintdef(oid) into v_def
    from pg_constraint
   where conrelid = 'transactions'::regclass
     and conname = 'transactions_source_check';
  if v_def is null then
    v_values := array['csv','amex_alert','chase_alert','plaid','manual','restored'];
  elsif v_def like '%''teller''%' then
    return; -- already widened
  else
    select array_agg(distinct m[1]) into v_values
      from regexp_matches(v_def, '''([^'']+)''', 'g') as m;
  end if;
  if v_values is null or array_length(v_values, 1) is null then
    raise exception 'could not read transactions_source_check values; widen manually';
  end if;
  v_values := array_append(v_values, 'teller');
  alter table transactions drop constraint if exists transactions_source_check;
  execute format(
    'alter table transactions add constraint transactions_source_check check (source in (%s))',
    (select string_agg(quote_literal(v), ', ') from unnest(v_values) as v));
end $$;

-- ------------------------------------------------------------------
-- 2. Enrollments: one row per Teller enrollment (one bank login).
-- ------------------------------------------------------------------
create table if not exists teller_enrollments (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  enrollment_id text not null,
  institution_name text,
  user_id text,
  access_token_encrypted text not null,
  status text not null default 'active'
    check (status in ('active', 'disconnected')),
  environment text not null default 'sandbox'
    check (environment in ('sandbox', 'development', 'production')),
  last_synced_at timestamptz,
  disconnected_at timestamptz,
  disconnected_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (household_id, enrollment_id)
);

create index if not exists teller_enrollments_household_idx
  on teller_enrollments (household_id, status);
create index if not exists teller_enrollments_enrollment_idx
  on teller_enrollments (enrollment_id);

alter table teller_enrollments enable row level security;
-- No member policies and no grants: clients read the view only.
revoke all on table teller_enrollments from public, authenticated, anon;
grant select, insert, update, delete on table teller_enrollments to service_role;

-- Public view: every display column EXCEPT the ciphertext.
-- Explicit list (never select *) so a future sensitive column is
-- not silently exposed. Owner-run view with its own membership
-- predicate, same as plaid_items_public.
create or replace view public.teller_enrollments_public as
  select
    id,
    household_id,
    enrollment_id,
    institution_name,
    status,
    environment,
    last_synced_at,
    disconnected_at,
    created_at
  from teller_enrollments
  where household_id in (select household_id from household_members
                         where user_id = auth.uid());

grant select on public.teller_enrollments_public to authenticated;
revoke all on public.teller_enrollments_public from public, anon;

-- ------------------------------------------------------------------
-- 3. Accounts carried by an enrollment (display, duplicate
-- coverage, webhook account -> household lookup). No balances, no
-- account numbers: transactions product only.
-- ------------------------------------------------------------------
create table if not exists teller_accounts (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  enrollment_id text not null,
  account_id text not null,
  name text,
  type text,
  subtype text,
  last_four text,
  institution_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (household_id, account_id)
);

create index if not exists teller_accounts_household_idx
  on teller_accounts (household_id, enrollment_id);
create index if not exists teller_accounts_account_idx
  on teller_accounts (account_id);

alter table teller_accounts enable row level security;
drop policy if exists "members read own teller accounts" on teller_accounts;
create policy "members read own teller accounts"
  on teller_accounts for select
  using (household_id in (select household_id from household_members
                          where user_id = auth.uid()));
grant select on table teller_accounts to authenticated;
revoke insert, update, delete on table teller_accounts from authenticated, anon, public;
grant select, insert, update, delete on table teller_accounts to service_role;

-- ------------------------------------------------------------------
-- 4. Connect nonces: issued by teller-connect-config, consumed
-- once by teller-exchange. Only the SHA-256 hash is stored.
-- ------------------------------------------------------------------
create table if not exists teller_connect_nonces (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  nonce_hash text not null,
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  unique (household_id, nonce_hash)
);

create index if not exists teller_connect_nonces_expiry_idx
  on teller_connect_nonces (expires_at);

alter table teller_connect_nonces enable row level security;
revoke all on table teller_connect_nonces from public, authenticated, anon;
grant select, insert, update, delete on table teller_connect_nonces to service_role;

-- Verification (run manually after applying):
--   select has_table_privilege('authenticated','teller_enrollments','SELECT'); -- false
--   select has_table_privilege('authenticated','teller_enrollments_public','SELECT'); -- true
--   select column_name from information_schema.columns
--     where table_name = 'teller_enrollments_public'; -- no access_token_encrypted
--   select pg_get_constraintdef(oid) from pg_constraint
--     where conname = 'transactions_source_check'; -- includes 'teller'
