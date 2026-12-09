-- Household Budget — surplus destination (Dec 9, 2026).
--
-- OWNER DIRECTION (Dec 9, 2026, 10:52 AM, reaffirmed 2:10 PM):
-- the user can CHOOSE where week-close surplus goes, but the
-- AUTOMATIC/DEFAULT destination is to pay down debt. It can NEVER
-- happen silently — a popup/banner must name the amount and where
-- it went. Fund rules/settings belong where the user is looking at
-- that fund.
--
-- THE PROBLEM: at week close, leftover first pays carried debt
-- (surplusToDebt); the remainder becomes surplus, sits in
-- surplus_releases Pending 7 days, then releaseDue offsets any fund
-- shortfall first and puts the remainder into the Extra Spending
-- fund via fund_ledger kind 'release'. The $15.81 from week Nov 22,
-- 2026 slid into Extra Spending on Dec 6, 2026 without notice.
-- This file does NOT change that past move, and does NOT change the
-- close-time surplus-to-debt step: the setting governs ONLY the
-- release destination of the remainder.
--
-- WHAT THIS FILE DOES:
--   * households gains the setting: surplus_destination
--     ('debt' | 'extra_spending' | 'tzedaka' | 'event_fund',
--     default 'debt') + surplus_destination_fund_id (only for
--     'event_fund').
--   * set_surplus_destination RPC (admin-only, SECURITY DEFINER):
--     validates, writes the setting, audits. Returns the
--     destination. A change applies from the NEXT week that closes.
--   * surplus_releases gains a snapshot: destination +
--     destination_fund_id, stamped by week-close when the release
--     is created at close time. NULL on old rows means legacy
--     'extra_spending'. A setting change after close does NOT
--     redirect an already-pending surplus.
--   * Release routing (in week-close's releaseDue, companion
--     change): shortfall offsets FIRST, unchanged; then toFund is
--     routed by the snapshotted destination:
--       - extra_spending: fund_ledger kind 'release' (unchanged).
--       - debt: pay min(toFund, debt) via a debt_payments row with
--         NEW source 'surplus_release'; any remainder falls back
--         to Extra Spending (notice fell_back=true,
--         fallback_reason='no_debt'). Zero debt: the whole toFund
--         falls back the same way.
--       - tzedaka: NO server money row (charity is app-side, same
--         as refund decisions — the app credits Tzedaka Available
--         from the notice).
--       - event_fund: the event fund's cap rises by toFund
--         (credit_event_fund, atomic increment, same as refund
--         decisions). Fund gone by release time: fall back to
--         Extra Spending (fell_back=true, reason='fund_gone').
--   * surplus_notices: one row per released week, created by
--     releaseDue AFTER the money moves and only when this run won
--     the claim. Created EVEN when toFund = 0 (all surplus covered
--     the shortfall). amount_cents is the amount that arrived at
--     the FINAL destination (after fallback); when a debt payment
--     fell back in part, the debt-paid part is
--     (surplus_cents - shortfall_cents) - amount_cents. Unique on
--     (household_id, week_start) + insert-or-ignore on 23505, so a
--     re-run never creates a second notice for the same week.
--   * dismiss_surplus_notice RPC (any household member, SECURITY
--     DEFINER): sets dismissed_at, idempotent.
--   * debt_payments source CHECK gains 'surplus_release', and
--     debt_balance_cents counts it (live body + one source).
--     NOTE: there is deliberately NO partial unique index on
--     (household_id, week_start) for 'surplus_release' — unlike
--     'surplus' (one per closed week), several releases can land
--     in the SAME current week, each paying debt separately.
--     Idempotency rests on releaseDue's claim (one claim per
--     release week), as for every other release money move.
--   * Counting a payment source in THREE places (allowance
--     precedent, supabase/allowance-as-source.sql): SQL
--     debt_balance_cents here, engine.mjs debtPaymentsAfterClose
--     and the week-close walk's debtPaymentsByWeek (companion
--     change). A 'surplus_release' payment is dated to the
--     CURRENT week at release time — a week the walk WILL close —
--     so the engine must count it or the next close would
--     re-inflate the debt by the payment (and compute-week would
--     keep showing the pre-payment debt until then). 'surplus'
--     stays excluded everywhere: it is already netted into
--     outgoing_debt_cents. ('refund' is counted by the SQL only —
--     pre-existing Dec 9 divergence, out of scope here; the
--     refund payment is dated to the refund's week, not the
--     current week, so the chain question is different there.)
--
-- COMPANION CHANGES (same PR):
--   * supabase/functions/week-close/index.ts: stamp the setting
--     at close time (fallback variants so a DB without the columns
--     yet still closes); route + notice in releaseDue.
--   * supabase/functions/week-close/engine.mjs AND
--     supabase/functions/compute-week/engine.mjs (identical files):
--     debtPaymentsAfterClose counts 'surplus_release'.
--   * App: setting editor where the user looks at the fund,
--     notice banner/popup naming amount + destination, Tzedaka
--     Available credit from the notice.
--
-- LIVE-HOME NOTE: debt_balance_cents here is the live body fetched
-- Dec 9, 2026 + 'surplus_release'. The copies in
-- supabase/debt-fund.sql (stale: no 'allowance'), supabase/
-- add-set-debt.sql (stale: no 'refund') and supabase/
-- refund-destination-decisions.sql (stale: no 'surplus_release')
-- must NOT be re-applied as-is.
--
-- Apply via the Supabase SQL editor, in order. Additive, except
-- the debt_balance_cents re-create (verbatim live body + one
-- source) and the debt_payments CHECK drop/re-add. Re-running is
-- safe (IF NOT EXISTS / drop-if-exists guards).

-- ---------------------------------------------------------------------
-- 1. Setting storage on households.
-- ---------------------------------------------------------------------
alter table public.households
  add column if not exists surplus_destination text not null default 'debt';
alter table public.households
  add column if not exists surplus_destination_fund_id uuid
    references public.event_funds(id) on delete set null;

-- Destination values.
alter table public.households drop constraint if exists households_surplus_destination_values_check;
alter table public.households add constraint households_surplus_destination_values_check
  check (surplus_destination in ('debt', 'extra_spending', 'tzedaka', 'event_fund'));
-- An event-fund destination names the fund; every other
-- destination names none. (Same shape as the refund decision
-- table's check in refund-destination-decisions.sql §1.)
alter table public.households drop constraint if exists households_surplus_destination_fund_check;
alter table public.households add constraint households_surplus_destination_fund_check
  check ((surplus_destination = 'event_fund' and surplus_destination_fund_id is not null)
      or (surplus_destination <> 'event_fund' and surplus_destination_fund_id is null));

-- ---------------------------------------------------------------------
-- 2. Snapshot on surplus_releases.
--    NULL destination on old rows means legacy 'extra_spending'.
-- ---------------------------------------------------------------------
alter table public.surplus_releases
  add column if not exists destination text;
alter table public.surplus_releases
  add column if not exists destination_fund_id uuid
    references public.event_funds(id) on delete set null;
alter table public.surplus_releases drop constraint if exists surplus_releases_destination_check;
alter table public.surplus_releases add constraint surplus_releases_destination_check
  check (destination is null
      or destination in ('debt', 'extra_spending', 'tzedaka', 'event_fund'));

-- ---------------------------------------------------------------------
-- 3. Notice table: one row per released week.
-- ---------------------------------------------------------------------
create table if not exists public.surplus_notices (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  week_start date not null,
  surplus_cents integer not null,
  amount_cents integer not null,
  shortfall_cents integer not null default 0,
  destination text not null
    check (destination in ('debt', 'extra_spending', 'tzedaka', 'event_fund')),
  destination_fund_id uuid references public.event_funds(id) on delete set null,
  destination_name text not null,
  fell_back boolean not null default false,
  fallback_reason text
    check (fallback_reason in ('no_debt', 'fund_gone') or fallback_reason is null),
  dismissed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (household_id, week_start)
);
create index if not exists surplus_notices_household_idx
  on public.surplus_notices (household_id, created_at desc);

alter table public.surplus_notices enable row level security;
drop policy if exists "members read own surplus notices" on public.surplus_notices;
create policy "members read own surplus notices"
  on public.surplus_notices for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.surplus_notices to authenticated;

-- ---------------------------------------------------------------------
-- 4. debt_payments source CHECK gains 'surplus_release'.
--    Live CHECK (verified Dec 9, 2026): extra_fund, surplus,
--    clear, allowance, refund.
-- ---------------------------------------------------------------------
alter table public.debt_payments drop constraint if exists debt_payments_source_check;
alter table public.debt_payments add constraint debt_payments_source_check
  check (source in ('extra_fund', 'surplus', 'clear', 'allowance', 'refund', 'surplus_release'));

-- ---------------------------------------------------------------------
-- 5. debt_balance_cents counts 'surplus_release' payments.
--    Live body (verified Dec 9, 2026) + one source. A release-time
--    payment toward debt reduces the balance exactly like an
--    extra_fund payment does. 'surplus' stays excluded: it is
--    already inside the close that recorded it.
-- ---------------------------------------------------------------------
create or replace function public.debt_balance_cents(p_household_id uuid)
returns integer
language plpgsql
stable
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_close_week date;
  v_outgoing integer;
  v_cuts integer := 0;
  v_payments integer := 0;
  v_adjustments integer := 0;
begin
  select week_start, outgoing_debt_cents into v_close_week, v_outgoing
    from public.week_closes
    where household_id = p_household_id and week_start < v_cur_week
    order by week_start desc limit 1;
  if not found then return 0; end if;
  select coalesce(sum(debt_reduction_cents), 0) into v_cuts
    from public.restoration_entries
    where household_id = p_household_id
      and week_start > v_close_week and week_start <= v_cur_week;
  select coalesce(sum(amount_cents), 0) into v_payments
    from public.debt_payments
    where household_id = p_household_id
      and source in ('extra_fund', 'clear', 'allowance', 'refund', 'surplus_release')
      and week_start > v_close_week and week_start <= v_cur_week;
  -- E-F4 (Dec 3, 2026): manual Add/Set deltas, same window —
  -- signed, so a Set down is a negative delta and a Set up is
  -- positive. Without this the adjustments were invisible until
  -- the next close, and add_debt/set_debt computed their new
  -- balance from a stale base.
  select coalesce(sum(amount_cents), 0) into v_adjustments
    from public.debt_adjustments
    where household_id = p_household_id
      and week_start > v_close_week and week_start <= v_cur_week;
  return greatest(0, v_outgoing - v_cuts - v_payments + v_adjustments);
end;
$$;

-- ---------------------------------------------------------------------
-- 6. credit_event_fund(p_fund_id, p_amount_cents) — atomic cap
--    increment for the event-fund release destination.
--    Returns the fund's name, or NULL when the fund is gone (the
--    caller then falls back to Extra Spending). Service-role only:
--    the Edge Function calls it with the service key; members must
--    never be able to credit an arbitrary fund. The read-then-write
--    alternative would lose an increment when two releases land on
--    the same fund in one run.
-- ---------------------------------------------------------------------
create or replace function public.credit_event_fund(p_fund_id uuid, p_amount_cents integer)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text;
begin
  if p_amount_cents is null or p_amount_cents <= 0 then
    raise exception 'amount must be positive';
  end if;
  update public.event_funds
     set amount_cents = amount_cents + p_amount_cents
   where id = p_fund_id
   returning name into v_name;
  if not found then return null; end if;
  return v_name;
end;
$$;
revoke execute on function public.credit_event_fund(uuid, integer) from public;
grant execute on function public.credit_event_fund(uuid, integer) to service_role;

-- ---------------------------------------------------------------------
-- 7. set_surplus_destination(p_household_id, p_destination,
--    p_fund_id) — admin-only. Sets the household's surplus
--    destination. Future-only: it applies from the next week that
--    closes; an already-pending surplus keeps its close-time
--    snapshot. Returns the destination.
--    Pattern: set_debt_repayment_rule (debt-fund.sql §5) +
--    decide_refund_destination (refund-destination-decisions.sql
--    §4) — admin check, destination validation, event-fund
--    household check, audit_log row.
-- ---------------------------------------------------------------------
create or replace function public.set_surplus_destination(
  p_household_id uuid, p_destination text, p_fund_id uuid default null)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fund event_funds%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_destination is null
     or p_destination not in ('debt', 'extra_spending', 'tzedaka', 'event_fund') then
    raise exception 'invalid destination: % (expected debt, extra_spending, tzedaka or event_fund)', coalesce(p_destination, '');
  end if;
  if not exists (select 1 from public.households where id = p_household_id) then
    raise exception 'household not found';
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- Event-fund destination names a fund in this household.
  if p_destination = 'event_fund' then
    if p_fund_id is null then raise exception 'an event fund destination needs a fund'; end if;
    select * into v_fund from public.event_funds where id = p_fund_id;
    if not found then raise exception 'fund not found'; end if;
    if v_fund.household_id <> p_household_id then
      raise exception 'fund is in a different household';
    end if;
  elsif p_fund_id is not null then
    raise exception 'a fund is only used with the event_fund destination';
  end if;
  update public.households
     set surplus_destination = p_destination,
         surplus_destination_fund_id = p_fund_id
   where id = p_household_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Surplus destination changed',
          'Week-close surplus will go to ' || p_destination
          || case when p_destination = 'event_fund' then ' (' || coalesce(v_fund.name, '') || ')'
                  else '' end
          || ' (applies from the next week that closes; already-pending surplus keeps its close-time destination).');
  return p_destination;
end;
$$;
revoke execute on function public.set_surplus_destination(uuid, text, uuid) from public;
grant execute on function public.set_surplus_destination(uuid, text, uuid) to authenticated;

-- ---------------------------------------------------------------------
-- 8. dismiss_surplus_notice(p_notice_id) — any household member.
--    Sets dismissed_at where it is still NULL (idempotent).
--    Mirror of dismiss_late_charge_notice
--    (late-charge-notices.sql).
-- ---------------------------------------------------------------------
create or replace function public.dismiss_surplus_notice(p_notice_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_household uuid;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select household_id into v_household from public.surplus_notices where id = p_notice_id;
  if not found then raise exception 'notice not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_household and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;
  update public.surplus_notices set dismissed_at = now()
    where id = p_notice_id and dismissed_at is null;
end;
$$;
revoke execute on function public.dismiss_surplus_notice(uuid) from public;
grant execute on function public.dismiss_surplus_notice(uuid) to authenticated;
