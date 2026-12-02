-- R13 Charity — APPLIED LIVE Nov 9, 2026, step 4 (RPC BODIES ONLY;
-- the §1 kind-constraint step was NOT run — see the NEVER-RUN banner
-- on §1 below). Verified Nov 9: all five charity RPCs live, P2-B14
-- bigint in record_charity_income / correct_charity_income, kind
-- constraint still the live 8-kind list. Do NOT re-apply this file
-- blindly: a whole-file re-apply on Nov 9 resurrected the stale 7-arg
-- record_charity_gift overload live (R4-BE-1) — the gift definition
-- in this file is now the single canonical 8-arg copy, and the 7-arg
-- overload is removed live only by
-- supabase/drop-record-charity-gift-7arg.sql (owner approval).
-- The "PREPARED ONLY" header this file carried before is stale
-- (R4-BE-2, Nov 9, 2026).
--
-- Basis (owner decisions, Nov 3, 2026): charity is 10% of money
-- actually received plus manually entered amounts, starting November
-- 1, 2026. Per-income overrides REPLACE the default (they never
-- stack); a global default change applies to future incomes only,
-- unless an old income is explicitly corrected. Transfers, refunds,
-- reimbursements, loans, and Extra Fund top-ups never auto-accrue:
-- income reaches this ledger only through record_charity_income,
-- which the admin calls deliberately. Nothing here classifies a bank
-- row by name similarity, and nothing here touches weekly math:
--   * 'charity' is a new transactions kind. compute-week and the
--     client week panel only count kind charge/fund_charge (charges)
--     and kind refund (refunds), so a charity row automatically sits
--     OUTSIDE weekly spending, allowance, and debt math.
--   * Given counts only kind='charity' rows with state='verified',
--     not excluded, dated on/after 2026-11-01. A pending (provisional)
--     donation counts in nothing until it posts AND an admin
--     confirms it with mark_transaction_charity.
--   * Locked weeks are never rewritten: mark_transaction_charity
--     refuses a row whose Sunday week ended more than 28 days before
--     the current Sunday week (the engine's lock rule). Locked-week
--     reclassification via the restoration pattern is a later slice,
--     not invented here.
--   * Splits are not in this slice: a bank charge is marked as a
--     gift whole, or not at all. Splitting one charge into a gift
--     part and a spending part needs a server week-math change and
--     is deliberately left out.
-- Corrections are append-only: correct_charity_income marks the old
-- income row 'reversed' and inserts a replacement (replaces_id set);
-- no income row is ever edited or deleted. Rates are integer basis
-- points (1000 = 10%); committed per income is half-up rounded:
-- (amount_cents::bigint * rate_bp + 5000) / 10000. The product runs
-- in bigint, NOT int4 (P2-B14, Nov 8, 2026): in int4 the product
-- overflows above ~$21.5k of income at the 10% default rate
-- (2,147,484 cents x 1000 = 2,147,484,000 > int4 max 2,147,483,647;
-- the first audit's "~$214k" was 10x too high — the true threshold
-- at 10% is ~$21.5k, and at a 100% rate it is ~$2.1k), erroring the
-- RPC instead of recording the income. The half-up rounding itself
-- is unchanged, and the committed result still fits integer cents
-- (it never exceeds amount_cents), so no stored column changes:
-- charity_income has no committed_cents column — committed is
-- computed in the RPCs and returned, never stored — and
-- amount_cents / rate_bp stay integer inputs bounded by their
-- CHECKs (a caller passing an amount past int4 range fails at the
-- parameter boundary, it cannot silently overflow).
begin;
-- NEVER RUN §1 (R4-BE-1, Nov 9, 2026 — same treatment as
-- supabase/create-household-name.sql, which is marked SUPERSEDED,
-- NEVER APPLY). §1 drops the live transactions kind constraint and
-- re-adds a 6-kind list (missing 'transfer' and 'income'): running
-- it today would fail outright if any transfer/income rows exist,
-- or silently narrow the live 8-kind constraint. The live 8-kind
-- constraint is owned by supabase/refund-classification-income-kind.sql
-- (applied live Nov 9, 2026, step 3). Step 4 of the Nov 9 P2 apply
-- correctly skipped §1; this banner exists so the next applier does
-- too. The RPC bodies below (§2 onward) are the only re-appliable
-- part of this file.
-- 1. Extend the transactions kind check with 'charity', following the
-- payment-kind.sql pattern (look the constraint up, drop it, re-add).
do $$
declare
  c text;
begin
  select conname into c
    from pg_constraint
   where conrelid = 'transactions'::regclass
     and contype = 'c'
     and pg_get_constraintdef(oid) like '%fund_charge%';
  if c is not null then
    execute 'alter table transactions drop constraint ' || quote_ident(c);
  end if;
end $$;
alter table transactions
  add constraint transactions_kind_check
  check (kind in ('charge', 'refund', 'fund_charge', 'payment', 'cashback', 'charity'));

-- 2. Charity settings + income ledger. Writes go through the RPCs
-- only (admin-only, SECURITY DEFINER); members read their household.
create table if not exists public.charity_settings (
  household_id uuid primary key references public.households(id) on delete cascade,
  default_rate_bp integer not null default 1000 check (default_rate_bp between 0 and 10000),
  updated_at timestamptz not null default now()
);
create table if not exists public.charity_income (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  source_label text not null default 'Income',
  amount_cents integer not null check (amount_cents > 0),
  income_date date not null,
  rate_bp integer not null check (rate_bp between 0 and 10000),
  status text not null default 'active' check (status in ('active', 'reversed')),
  replaces_id uuid references public.charity_income(id) on delete set null,
  note text not null default '',
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
alter table public.charity_settings enable row level security;
alter table public.charity_income enable row level security;
drop policy if exists "members read own charity settings" on public.charity_settings;
create policy "members read own charity settings"
  on public.charity_settings for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
drop policy if exists "members read own charity income" on public.charity_income;
create policy "members read own charity income"
  on public.charity_income for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.charity_settings to authenticated;
grant select on public.charity_income to authenticated;

-- Shared admin guard, kept inline per RPC (no helper function to
-- keep the approval surface exactly these five RPCs).
create or replace function public.set_charity_default_rate(
  p_household_id uuid, p_rate_bp integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_rate_bp is null or p_rate_bp < 0 or p_rate_bp > 10000 then raise exception 'rate must be between 0 and 10000 basis points'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  insert into public.charity_settings (household_id, default_rate_bp, updated_at)
  values (p_household_id, p_rate_bp, now())
  on conflict (household_id)
  do update set default_rate_bp = excluded.default_rate_bp, updated_at = now();
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Charity default rate changed',
          'Default charity rate set to ' || p_rate_bp::text || ' basis points (applies to future incomes only).');
end;
$$;

-- Dec 2, 2026: record_charity_income gains p_create_transaction
-- (default false). When true (Record Income form only), the income
-- also creates its transactions row (kind 'income', negative
-- amount) in the same call, and the new charity_income row links
-- to it. The Add to Charity path (100% rate, source "Manual add")
-- does not pass the flag, so it keeps writing charity only.
-- The 6-arg overload is dropped first: CREATE OR REPLACE with a
-- new signature would leave the old overload live (same trap as
-- the 7-arg record_charity_gift, R4-BE-1). Existing 6-arg callers
-- (incl. the frozen web app) keep working — the 7th parameter
-- has a default.
drop function if exists public.record_charity_income(uuid, integer, date, text, integer, text);
create or replace function public.record_charity_income(
  p_household_id uuid, p_amount_cents integer, p_income_date date,
  p_source_label text, p_rate_bp integer, p_note text,
  p_create_transaction boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_rate integer;
  v_label text;
  v_id uuid;
  v_tx_id uuid;
  v_committed bigint;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if p_income_date is null or p_income_date < date '2026-11-01' then raise exception 'charity starts November 2026'; end if;
  if p_rate_bp is not null and (p_rate_bp < 0 or p_rate_bp > 10000) then raise exception 'rate must be between 0 and 10000 basis points'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select default_rate_bp into v_rate from public.charity_settings where household_id = p_household_id;
  v_rate := coalesce(p_rate_bp, v_rate, 1000);
  v_label := nullif(btrim(coalesce(p_source_label, '')), '');
  if v_label is null then v_label := 'Income'; end if;
  -- P2-B14: bigint product — the int4 product overflows above
  -- ~$21.5k income at the 10% default rate (see file header).
  v_committed := (p_amount_cents::bigint * v_rate + 5000) / 10000;
  if coalesce(p_create_transaction, false) then
    -- The transaction row IS the income: kind 'income', negative
    -- amount (income is stored negative), source manual,
    -- provisional. This insert does NOT re-accrue charity: the
    -- sync trigger (trg_sync_charity_on_reclassify) fires on
    -- UPDATE only, and this RPC writes the charity row directly.
    -- The random-suffix hash means two real identical incomes
    -- never collide (no unique constraint on dedupe_hash, by
    -- design — see the dedupe note in the repo).
    insert into public.transactions
      (household_id, date, merchant, amount_cents, kind, source, state, card_suffix, dedupe_hash, excluded)
    values (p_household_id, p_income_date, v_label, -p_amount_cents, 'income', 'manual', 'provisional', '0000',
            'manual-' || gen_random_uuid()::text, false)
    returning id into v_tx_id;
  end if;
  insert into public.charity_income
    (household_id, source_label, amount_cents, income_date, rate_bp, note, created_by, transaction_id)
  values (p_household_id, v_label, p_amount_cents, p_income_date, v_rate,
          left(btrim(coalesce(p_note, '')), 120), auth.uid(), v_tx_id)
  returning id into v_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Charity income recorded',
          'Income ' || v_label || ' ' || p_amount_cents::text || ' cents on ' || p_income_date::text
          || ' at ' || v_rate::text || ' basis points commits ' || v_committed::text || ' cents to charity.');
  return jsonb_build_object('income_id', v_id, 'rate_bp', v_rate, 'committed_cents', v_committed,
                             'transaction_id', v_tx_id);
end;
$$;

create or replace function public.correct_charity_income(
  p_income_id uuid, p_amount_cents integer, p_income_date date,
  p_source_label text, p_rate_bp integer, p_note text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_old charity_income%rowtype;
  v_rate integer;
  v_label text;
  v_id uuid;
  v_committed bigint;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_old from public.charity_income where id = p_income_id;
  if not found then raise exception 'income not found'; end if;
  if v_old.status <> 'active' then raise exception 'income is not active'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if p_income_date is null or p_income_date < date '2026-11-01' then raise exception 'charity starts November 2026'; end if;
  if p_rate_bp is not null and (p_rate_bp < 0 or p_rate_bp > 10000) then raise exception 'rate must be between 0 and 10000 basis points'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_old.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  v_rate := coalesce(p_rate_bp, v_old.rate_bp);
  v_label := nullif(btrim(coalesce(p_source_label, '')), '');
  if v_label is null then v_label := v_old.source_label; end if;
  -- Dec 2, 2026: a linked transaction (created by
  -- record_charity_income with p_create_transaction) is corrected
  -- with the income, in the same call — otherwise the correction
  -- would leave a stale transaction row behind. The UPDATE fires
  -- the sync trigger (trg_sync_charity_on_reclassify), whose
  -- re-derive branch reverses the old active accrual and inserts
  -- an auto-accrued row at the ORIGINAL rate — so the active slot
  -- for this transaction is cleared right after (whichever row
  -- holds it now: the trigger's auto row, or the old row when the
  -- trigger did not fire, e.g. a merchant-only correction).
  -- Clearing the slot first means the replacement insert below
  -- can never hit the partial-unique index on
  -- (household_id, transaction_id) WHERE status = 'active'.
  -- The kind = 'income' guard is defensive: an active accrual
  -- implies the row is still income (reclassification away from
  -- income reverses the accrual first), so a non-income row is
  -- never rewritten here.
  if v_old.transaction_id is not null then
    update public.transactions
       set amount_cents = -p_amount_cents,
           date = p_income_date,
           merchant = v_label
     where id = v_old.transaction_id
       and kind = 'income';
    update public.charity_income
       set status = 'reversed'
     where household_id = v_old.household_id
       and transaction_id = v_old.transaction_id
       and status = 'active';
  end if;
  -- Append-only correction: the old row stays, marked reversed.
  update public.charity_income set status = 'reversed' where id = p_income_id;
  -- P2-B14: bigint product — the int4 product overflows above
  -- ~$21.5k income at the 10% default rate (see file header).
  v_committed := (p_amount_cents::bigint * v_rate + 5000) / 10000;
  insert into public.charity_income
    (household_id, source_label, amount_cents, income_date, rate_bp, replaces_id, note, created_by, transaction_id)
  values (v_old.household_id, v_label, p_amount_cents, p_income_date, v_rate, p_income_id,
          left(btrim(coalesce(p_note, '')), 120), auth.uid(), v_old.transaction_id)
  returning id into v_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_old.household_id, auth.uid(), 'admin', 'Charity income corrected',
          'Income ' || v_old.source_label || ' ' || v_old.amount_cents::text || ' cents reversed and replaced by '
          || v_label || ' ' || p_amount_cents::text || ' cents at ' || v_rate::text
          || ' basis points, committing ' || v_committed::text || ' cents.');
  return jsonb_build_object('income_id', v_id, 'rate_bp', v_rate, 'committed_cents', v_committed);
end;
$$;

-- record_charity_gift — SINGLE CANONICAL COPY (R4-BE-1, Nov 9, 2026):
-- the 8-arg idempotent version from supabase/r13-gift-idempotency.sql
-- (applied live Nov 3, 2026). The 7-arg pre-idempotency definition
-- this file used to carry was resurrected live by the Nov 9 P2
-- step-4 "RPC bodies only" apply of this file (live oids 18506 =
-- 8-arg, 18701 = 7-arg): CREATE OR REPLACE on the 7-arg signature
-- does not touch the 8-arg overload. This copy keeps the idempotency
-- file's drop-first line, so a future re-apply of THIS file drops
-- the 7-arg overload instead of resurrecting it. Requires
-- transactions.client_key + the partial unique index from
-- r13-gift-idempotency.sql (both live since Nov 3, 2026).
drop function if exists public.record_charity_gift(uuid, text, integer, date, text, text, text);
create or replace function public.record_charity_gift(
  p_household_id uuid, p_merchant text, p_amount_cents integer, p_date date,
  p_card_suffix text, p_note text, p_dedupe_hash text, p_client_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_merchant text;
  v_suffix text;
  v_hash text;
  v_key text;
  v_id uuid;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if p_date is null or p_date < date '2026-11-01' then raise exception 'charity starts November 2026'; end if;
  v_merchant := upper(btrim(coalesce(p_merchant, '')));
  if v_merchant = '' then raise exception 'organization is required'; end if;
  v_suffix := nullif(btrim(coalesce(p_card_suffix, '')), '');
  if v_suffix is null then v_suffix := '0000'; end if;
  if v_suffix !~ '^[0-9]{4}$' then raise exception 'card suffix must be exactly 4 digits'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  v_key := nullif(btrim(coalesce(p_client_key, '')), '');
  if v_key is not null then
    -- Exact replay of an intended gift: return the original row,
    -- write nothing, and never double-count Given.
    select id into v_id from public.transactions
     where household_id = p_household_id and client_key = v_key;
    if found then
      return jsonb_build_object('transaction_id', v_id, 'replayed', true);
    end if;
  end if;
  -- A gift entered by hand is explicitly confirmed by the admin
  -- entering it, so it posts as verified (Given) at once. It is
  -- kind 'charity', so it never enters weekly spending math.
  v_hash := nullif(btrim(coalesce(p_dedupe_hash, '')), '');
  if v_hash is null then
    -- Fallback only (the client always sends a hash with a per-submit
    -- nonce, so two real identical gifts on one day never collide).
    v_hash := md5('charity|' || p_date::text || '|' || v_merchant || '|' || p_amount_cents::text || '|' || v_suffix || '|' || gen_random_uuid()::text);
  end if;
  insert into public.transactions
    (household_id, date, merchant, amount_cents, card_suffix, source, state, kind, dedupe_hash, client_key)
  values (p_household_id, p_date, v_merchant, p_amount_cents, v_suffix, 'manual', 'verified', 'charity', v_hash, v_key)
  on conflict (household_id, client_key) where client_key is not null do nothing
  returning id into v_id;
  if v_id is null and v_key is not null then
    -- Lost a race with an identical key: return the row that won.
    select id into v_id from public.transactions
     where household_id = p_household_id and client_key = v_key;
    if v_id is null then raise exception 'gift idempotency conflict without a stored row'; end if;
    return jsonb_build_object('transaction_id', v_id, 'replayed', true);
  end if;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Charity gift recorded',
          'Gift ' || v_merchant || ' ' || p_amount_cents::text || ' cents on ' || p_date::text || '.');
  return jsonb_build_object('transaction_id', v_id, 'replayed', false);
end;
$$;

create or replace function public.mark_transaction_charity(p_transaction_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row transactions%rowtype;
  v_now date;
  v_cur_week date;
  v_tx_week date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_row from public.transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_row.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_row.kind <> 'charge' then raise exception 'only a charge can be marked as a charity gift'; end if;
  -- Pending gifts may be marked (owner, Nov 8, 2026): the row keeps
  -- its state, so Given — which counts verified charity rows only —
  -- stays $0 until the bank confirms it. A reversed row still refuses.
  -- See supabase/pending-charity-mark.sql, applied live Nov 8, 2026.
  if v_row.state not in ('provisional', 'verified') then raise exception 'only a pending or posted transaction can be marked as a charity gift'; end if;
  if v_row.excluded then raise exception 'an excluded transaction cannot be marked as a charity gift'; end if;
  if coalesce(v_row.fund_allocation_cents, 0) <> 0 then raise exception 'a transaction partly paid from the fund cannot be marked as a charity gift'; end if;
  if v_row.date < date '2026-11-01' then raise exception 'charity starts November 2026'; end if;
  -- Engine lock rule, in NY Sunday weeks: locked once the current
  -- Sunday week is more than 35 days after the transaction's Sunday
  -- week (week end + 28 days). Locked weeks are never rewritten.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  v_tx_week := v_row.date - extract(dow from v_row.date)::int;
  if v_cur_week > v_tx_week + 35 then raise exception 'week is locked: a locked-week gift cannot be marked here'; end if;
  update public.transactions set kind = 'charity' where id = p_transaction_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_row.household_id, auth.uid(), 'admin', 'Transaction marked as charity gift',
          v_row.merchant || ' ' || v_row.amount_cents::text || ' cents on ' || v_row.date::text
          || ' marked as a charity gift (now outside weekly spending).');
end;
$$;
revoke execute on function public.set_charity_default_rate(uuid, integer) from public;
grant execute on function public.set_charity_default_rate(uuid, integer) to authenticated;
revoke execute on function public.record_charity_income(uuid, integer, date, text, integer, text, boolean) from public;
grant execute on function public.record_charity_income(uuid, integer, date, text, integer, text, boolean) to authenticated;
revoke execute on function public.correct_charity_income(uuid, integer, date, text, integer, text) from public;
grant execute on function public.correct_charity_income(uuid, integer, date, text, integer, text) to authenticated;
revoke execute on function public.record_charity_gift(uuid, text, integer, date, text, text, text, text) from public;
grant execute on function public.record_charity_gift(uuid, text, integer, date, text, text, text, text) to authenticated;
revoke execute on function public.mark_transaction_charity(uuid) from public;
grant execute on function public.mark_transaction_charity(uuid) to authenticated;
commit;
