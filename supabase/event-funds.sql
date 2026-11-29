-- =====================================================================
-- Event spending funds — CORE ONLY (owner, Nov 27-28, 2026)
-- Sealed spec: a temporary/event spending fund is a named secondary
-- allowance (anniversary, holiday, vacation). A fund-tagged purchase
-- counts as a purchase, but against the fund — NOT against weekly
-- spending and NOT against charity.
--   (1) BUDGET CAP, NOT A MONEY POT — no money moves. Unspent
--       disappears with the card when the fund ends; nothing to
--       return or reconcile.
--   (2) THE TAG WORKS BOTH WAYS — assign a transaction to a fund,
--       move it back to regular spending, or move it to another fund.
--   (3) CORE FIRST — the recurring funding schedule is NOT built here.
--
-- Tables / columns:
--   event_funds — one row per fund. Active = status='active' AND
--     (ends_on IS NULL OR ends_on >= CURRENT_DATE).
--   transactions.event_fund_id — nullable FK to event_funds.
--     NOTE: fund_allocation_cents is the Extra Fund allocation and
--     is NOT reused here.
--   Ending a fund is a status change, NOT a delete, so already-tagged
--     transactions stay tagged (and out of weekly spending). An
--     explicit Delete untags its transactions back to regular
--     spending first (with a confirm dialog in the app that says so).
--
-- RPCs (all SECURITY DEFINER, admin-only, audited — same pattern as
-- supabase/04-admin-rpcs.sql / 05-transaction-mutation-rpcs.sql):
--   create_event_fund, update_event_fund, end_event_fund,
--   delete_event_fund, set_transaction_event_fund.
-- Tagging validates: only kind='spending'... (kind='charge') rows can
-- be tagged; fund and transaction must belong to the same household;
-- caller must be an admin of that household.
--
-- DEPLOY ORDER: apply this SQL live FIRST, then merge the engine
-- change (compute-week / week-close must select event_fund_id and
-- treat tagged rows as 0 in chargeContribution). The client is
-- fault-tolerant until the SQL lands (event_fund_id decodes as nil).
-- =====================================================================

-- ---------------------------------------------------------------------
-- Table: event_funds
-- ---------------------------------------------------------------------
create table if not exists public.event_funds (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  name text not null,
  amount_cents integer not null check (amount_cents > 0),
  duration_type text not null check (duration_type in ('lifetime', 'days', 'week', 'month', 'dates')),
  duration_days integer check (duration_days is null or duration_days > 0),
  starts_on date not null default current_date,
  ends_on date,
  status text not null default 'active' check (status in ('active', 'ended')),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (duration_type <> 'dates' or ends_on is not null),
  check (ends_on is null or ends_on >= starts_on)
);

comment on table public.event_funds is
  'Event spending funds (owner Nov 28, 2026): a named secondary allowance with a one-time cap. Budget cap, not a money pot — no money moves.';

-- ---------------------------------------------------------------------
-- Column: transactions.event_fund_id
-- ---------------------------------------------------------------------
alter table public.transactions
  add column if not exists event_fund_id uuid references public.event_funds(id) on delete set null;

create index if not exists idx_transactions_event_fund_id
  on public.transactions (event_fund_id) where event_fund_id is not null;
create index if not exists idx_event_funds_household_active
  on public.event_funds (household_id, status, ends_on);

-- ---------------------------------------------------------------------
-- RLS: household members only (same pattern as 02-rls-hardening.sql)
-- ---------------------------------------------------------------------
alter table public.event_funds enable row level security;

drop policy if exists event_funds_member_select on public.event_funds;
create policy event_funds_member_select on public.event_funds
  for select using (
    household_id in (select household_id from public.household_members where user_id = auth.uid())
  );

drop policy if exists event_funds_member_insert on public.event_funds;
create policy event_funds_member_insert on public.event_funds
  for insert with check (
    household_id in (select household_id from public.household_members where user_id = auth.uid())
  );

drop policy if exists event_funds_member_update on public.event_funds;
create policy event_funds_member_update on public.event_funds
  for update using (
    household_id in (select household_id from public.household_members where user_id = auth.uid())
  );

drop policy if exists event_funds_member_delete on public.event_funds;
create policy event_funds_member_delete on public.event_funds
  for delete using (
    household_id in (select household_id from public.household_members where user_id = auth.uid())
  );

-- Members must not write transactions.event_fund_id directly (02
-- revoked direct member UPDATE on transactions already); the tag
-- goes through set_transaction_event_fund below.

-- ---------------------------------------------------------------------
-- Helper: ends_on from a duration choice. Lifetime -> NULL.
-- 'dates' takes the explicit p_ends_on. 'days' takes p_duration_days.
-- 'week' = starts_on + 6 days (a 7-day span); 'month' = +1 month.
-- ---------------------------------------------------------------------
create or replace function public.event_fund_ends_on(
  p_duration_type text,
  p_duration_days integer,
  p_starts_on date,
  p_ends_on date
) returns date
language sql immutable
as $$
  select case p_duration_type
    when 'lifetime' then null
    when 'days' then p_starts_on + (p_duration_days - 1)
    when 'week' then p_starts_on + 6
    when 'month' then (p_starts_on + interval '1 month')::date - 1
    when 'dates' then p_ends_on
    else null
  end;
$$;

-- ---------------------------------------------------------------------
-- create_event_fund(p_household_id, p_name, p_amount_cents,
--   p_duration_type, p_duration_days, p_starts_on, p_ends_on)
--   returns uuid — admin only, audited.
-- ---------------------------------------------------------------------
create or replace function public.create_event_fund(
  p_household_id uuid,
  p_name text,
  p_amount_cents integer,
  p_duration_type text,
  p_duration_days integer default null,
  p_starts_on date default null,
  p_ends_on date default null
) returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_starts date := coalesce(p_starts_on, current_date);
  v_ends date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if p_name is null or btrim(p_name) = '' then raise exception 'a name is required'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be more than $0'; end if;
  if p_duration_type not in ('lifetime', 'days', 'week', 'month', 'dates') then
    raise exception 'unknown duration';
  end if;
  if p_duration_type = 'days' and (p_duration_days is null or p_duration_days <= 0) then
    raise exception 'days needs a number of days';
  end if;
  if p_duration_type = 'dates' and p_ends_on is null then
    raise exception 'exact dates need an end date';
  end if;
  v_ends := public.event_fund_ends_on(p_duration_type, p_duration_days, v_starts, p_ends_on);
  insert into event_funds (household_id, name, amount_cents, duration_type, duration_days, starts_on, ends_on, created_by)
    values (p_household_id, btrim(p_name), p_amount_cents, p_duration_type, p_duration_days, v_starts, v_ends, auth.uid())
    returning id into v_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Event fund created',
            'Event fund "' || btrim(p_name) || '" created with a ' || (p_amount_cents / 100.0)::text || ' allowance.');
  return v_id;
end;
$$;
revoke execute on function public.create_event_fund(uuid, text, integer, text, integer, date, date) from public;
grant execute on function public.create_event_fund(uuid, text, integer, text, integer, date, date) to authenticated;

-- ---------------------------------------------------------------------
-- update_event_fund(p_fund_id, p_name, p_amount_cents,
--   p_duration_type, p_duration_days, p_starts_on, p_ends_on)
--   returns void — admin only, audited. Any argument left NULL keeps
--   its current value, except p_ends_on under 'dates' (NULL there
--   means "keep", the same as the others — a dates fund keeps its
--   stored end date unless a new one is given).
-- ---------------------------------------------------------------------
create or replace function public.update_event_fund(
  p_fund_id uuid,
  p_name text default null,
  p_amount_cents integer default null,
  p_duration_type text default null,
  p_duration_days integer default null,
  p_starts_on date default null,
  p_ends_on date default null
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fund event_funds%rowtype;
  v_type text;
  v_days integer;
  v_starts date;
  v_ends date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_fund from event_funds where id = p_fund_id;
  if not found then raise exception 'event fund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_fund.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_fund.status <> 'active' then raise exception 'an ended fund cannot be changed'; end if;
  if p_name is not null and btrim(p_name) = '' then raise exception 'a name is required'; end if;
  if p_amount_cents is not null and p_amount_cents <= 0 then raise exception 'amount must be more than $0'; end if;
  v_type := coalesce(p_duration_type, v_fund.duration_type);
  if v_type not in ('lifetime', 'days', 'week', 'month', 'dates') then
    raise exception 'unknown duration';
  end if;
  v_days := coalesce(p_duration_days, v_fund.duration_days);
  if v_type = 'days' and (v_days is null or v_days <= 0) then
    raise exception 'days needs a number of days';
  end if;
  v_starts := coalesce(p_starts_on, v_fund.starts_on);
  -- Recompute ends_on from the (possibly new) duration, unless the
  -- caller gave an explicit end date for a 'dates' fund.
  if v_type = 'dates' and p_ends_on is not null then
    v_ends := p_ends_on;
  elsif v_type = 'dates' and p_duration_type is null and p_starts_on is null then
    v_ends := v_fund.ends_on;
  else
    v_ends := public.event_fund_ends_on(v_type, v_days, v_starts, coalesce(p_ends_on, v_fund.ends_on));
  end if;
  update event_funds
    set name = coalesce(nullif(btrim(p_name), ''), name),
        amount_cents = coalesce(p_amount_cents, amount_cents),
        duration_type = v_type,
        duration_days = case when v_type = 'days' then v_days else null end,
        starts_on = v_starts,
        ends_on = v_ends,
        updated_at = now()
    where id = p_fund_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_fund.household_id, auth.uid(), 'admin', 'Event fund updated',
            'Event fund "' || v_fund.name || '" updated.');
end;
$$;
revoke execute on function public.update_event_fund(uuid, text, integer, text, integer, date, date) from public;
grant execute on function public.update_event_fund(uuid, text, integer, text, integer, date, date) to authenticated;

-- ---------------------------------------------------------------------
-- end_event_fund(p_fund_id) returns void — admin only, audited.
-- Status change only: already-tagged transactions STAY tagged (and
-- out of weekly spending); the unspent cap simply disappears with
-- the card. Idempotent: ending an ended fund is a no-op success.
-- ---------------------------------------------------------------------
create or replace function public.end_event_fund(p_fund_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fund event_funds%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_fund from event_funds where id = p_fund_id;
  if not found then raise exception 'event fund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_fund.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_fund.status = 'ended' then return; end if;
  update event_funds set status = 'ended', updated_at = now() where id = p_fund_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_fund.household_id, auth.uid(), 'admin', 'Event fund ended',
            'Event fund "' || v_fund.name || '" ended. Unspent allowance disappeared with the card; tagged purchases stay as they were.');
end;
$$;
revoke execute on function public.end_event_fund(uuid) from public;
grant execute on function public.end_event_fund(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- delete_event_fund(p_fund_id) returns void — admin only, audited.
-- Untags the fund's transactions back to regular spending FIRST
-- (the app confirms this with the user), then deletes the fund.
-- ---------------------------------------------------------------------
create or replace function public.delete_event_fund(p_fund_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fund event_funds%rowtype;
  v_untagged integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_fund from event_funds where id = p_fund_id;
  if not found then raise exception 'event fund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_fund.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  update transactions set event_fund_id = null where event_fund_id = p_fund_id;
  get diagnostics v_untagged = row_count;
  delete from event_funds where id = p_fund_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_fund.household_id, auth.uid(), 'admin', 'Event fund deleted',
            'Event fund "' || v_fund.name || '" deleted; ' || v_untagged::text || ' purchase(s) moved back to regular spending.');
end;
$$;
revoke execute on function public.delete_event_fund(uuid) from public;
grant execute on function public.delete_event_fund(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- set_transaction_event_fund(p_transaction_id, p_fund_id)
--   returns void — admin only, audited. p_fund_id NULL untags the
--   row back to regular spending. Only kind='charge' rows can be
--   tagged (funds are for spending); the fund and the transaction
--   must belong to the same household; the fund must be active.
--   Tagging a spending row never touches charity: the charity
--   invariant (anything labelled income generates charity at the
--   set rate) is untouched — this RPC writes event_fund_id only.
-- ---------------------------------------------------------------------
create or replace function public.set_transaction_event_fund(
  p_transaction_id uuid,
  p_fund_id uuid default null
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_txn transactions%rowtype;
  v_fund event_funds%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_txn from transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_txn.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if p_fund_id is not null then
    if v_txn.kind <> 'charge' then raise exception 'only a purchase can go on an event fund'; end if;
    if v_txn.excluded = true or v_txn.state = 'reversed' then
      raise exception 'a trashed or reversed row cannot go on an event fund';
    end if;
    select * into v_fund from event_funds where id = p_fund_id;
    if not found then raise exception 'event fund not found'; end if;
    if v_fund.household_id <> v_txn.household_id then
      raise exception 'the fund and the purchase are in different households';
    end if;
    if v_fund.status <> 'active' or (v_fund.ends_on is not null and v_fund.ends_on < current_date) then
      raise exception 'that event fund has ended';
    end if;
  end if;
  update transactions set event_fund_id = p_fund_id where id = p_transaction_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_txn.household_id, auth.uid(), 'admin',
            case when p_fund_id is null then 'Purchase moved to regular spending' else 'Purchase moved to event fund' end,
            v_txn.merchant || ' ' || v_txn.amount_cents::text || ' cents'
            || case when p_fund_id is null then ' moved back to regular spending.'
                    else ' moved to event fund "' || v_fund.name || '".' end);
end;
$$;
revoke execute on function public.set_transaction_event_fund(uuid, uuid) from public;
grant execute on function public.set_transaction_event_fund(uuid, uuid) to authenticated;
