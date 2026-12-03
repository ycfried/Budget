-- Set-aside redesign (owner, Dec 3, 2026 — Model B + future weeks + on/off).
--
-- Model B: the set-aside is the WEEKLY TARGET going to Extra Spending; manual
-- "Add from Allowance" transfers count toward it, so the fund gets
-- max(set-aside, transfers) and the week-close top-up is
-- max(0, set-aside - transfers). Future weeks only: the amount + mode in
-- effect when a week STARTS is locked for that whole week; a mid-week change
-- only affects the NEXT week. On/off like the debt rule: 'off' pauses the
-- automatic weekly amount (the amount stays saved); manual moves still work.
--
-- PINNED CONTRACT (the app branch is built to exactly these names):
--   households.weekly_set_aside_mode  TEXT 'on' | 'off', DEFAULT 'on'
--   set_weekly_set_aside(p_household_id, p_cents, p_mode) — p_cents NULL =
--   amount unchanged, p_mode NULL = mode unchanged.
--
-- Snapshot mechanism: a dedicated table, NOT week_closes columns.
-- week_closes has no row for the OPEN week, and inserting one would mark the
-- week closed/frozen. So the snapshot lives in set_aside_week_snapshots,
-- keyed by the week it applies to. Row ABSENCE = unset (fall back to the live
-- household values). Columns are nullable and default to NULL, never 0 — a 0
-- amount is a genuine $0 set-aside, not "unset" (AGENTS.md: snapshot columns
-- default to NULL, never 0). The table is new, so there are no legacy 0 rows
-- to confuse with real values.
--
-- Applied live Dec 3, 2026 (before the PR merges): safe to apply alone — the
-- column defaults to 'on' (the live $75 stays active), the table starts empty
-- (functions fall back to live values), and the RPC keeps its 2-arg behaviour
-- via the defaults. The Model B math itself ships in the Edge Functions,
-- which deploy only when this PR merges with the app half.

alter table public.households
  add column if not exists weekly_set_aside_mode text not null default 'on'
  check (weekly_set_aside_mode in ('on', 'off'));

create table if not exists public.set_aside_week_snapshots (
  household_id uuid not null references public.households(id) on delete cascade,
  week_start date not null,
  set_aside_cents integer,
  mode text check (mode in ('on', 'off')),
  created_at timestamptz not null default now(),
  primary key (household_id, week_start)
);
alter table public.set_aside_week_snapshots enable row level security;
grant select on public.set_aside_week_snapshots to authenticated;
drop policy if exists "members read own set-aside snapshots" on public.set_aside_week_snapshots;
create policy "members read own set-aside snapshots"
  on public.set_aside_week_snapshots for select
  using (household_id in (select household_id from public.household_members where user_id = auth.uid()));
-- No insert/update grant to authenticated: only the service role (week-close)
-- writes snapshots, mirroring week_closes (see supabase/02-rls-hardening.sql).

-- set_weekly_set_aside gains p_mode (and p_cents becomes optional so the
-- app can toggle the mode without re-sending the amount). The old 2-arg
-- signature is dropped and replaced by the 3-arg with defaults, so existing
-- 2-arg calls keep working (p_mode NULL = mode unchanged). Mirror
-- set_base_allowance (supabase/04-admin-rpcs.sql §6): auth, admin-only,
-- row lock, audit, grants.
drop function if exists public.set_weekly_set_aside(uuid, integer);
create or replace function public.set_weekly_set_aside(
  p_household_id uuid, p_cents integer default null, p_mode text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_old_cents integer;
  v_old_mode text;
  v_new_cents integer;
  v_new_mode text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_cents is null and p_mode is null then raise exception 'nothing to change'; end if;
  if p_cents is not null and p_cents < 0 then raise exception 'set-aside must be non-negative'; end if;
  if p_mode is not null and p_mode not in ('on', 'off') then raise exception 'set-aside mode must be on or off'; end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select weekly_set_aside_cents, weekly_set_aside_mode into v_old_cents, v_old_mode
    from households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_new_cents := coalesce(p_cents, v_old_cents);
  v_new_mode := coalesce(p_mode, v_old_mode);
  update households
    set weekly_set_aside_cents = v_new_cents, weekly_set_aside_mode = v_new_mode
    where id = p_household_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Weekly set-aside changed',
            'Weekly set-aside changed from ' || v_old_cents::text || ' cents (' || coalesce(v_old_mode, 'on') || ') to ' || v_new_cents::text || ' cents (' || v_new_mode || ').');
end;
$$;
revoke execute on function public.set_weekly_set_aside(uuid, integer, text) from public;
grant execute on function public.set_weekly_set_aside(uuid, integer, text) to authenticated;

-- week_allowance_capacity_cents, Model B (Dec 3, 2026): the capacity is the
-- base less the debt payment less max(set-aside, fund transfers) less the
-- debt payments already made from the allowance — not the set-aside PLUS
-- the transfers (Model A stacking, which refused legitimate transfers
-- once the manual moves approached the set-aside). The set-aside + mode
-- come from this week's snapshot when one exists (locked at week open),
-- else the live household values; when the mode is off there is no
-- automatic set-aside, so only the transfers already made count. Guards
-- both transfer_allowance_to_fund and pay_debt_from_allowance.
create or replace function public.week_allowance_capacity_cents(p_household_id uuid)
returns integer
language plpgsql
stable
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_base integer;
  v_debt integer;
  v_mode text;
  v_bp integer;
  v_fixed integer;
  v_rule_missing boolean := false;
  v_rule_raw integer;
  v_payment integer;
  v_set_aside integer := 0;
  v_set_aside_mode text := 'on';
  v_snap_aside integer;
  v_snap_mode text;
  v_fund integer := 0;
  v_debt_allow integer := 0;
begin
  select coalesce(base_allowance_cents, 37500), coalesce(weekly_set_aside_cents, 0), coalesce(weekly_set_aside_mode, 'on')
    into v_base, v_set_aside, v_set_aside_mode
    from public.households where id = p_household_id;
  if not found then raise exception 'household not found'; end if;
  -- This week's snapshot, when the table exists and the week has one.
  -- A NULL snapshot column falls back to the live value (same rule as
  -- the Edge Functions); a missing row leaves the live values alone.
  if to_regclass('public.set_aside_week_snapshots') is not null then
    select coalesce(s.set_aside_cents, v_set_aside), coalesce(s.mode, v_set_aside_mode)
      into v_snap_aside, v_snap_mode
      from public.set_aside_week_snapshots s
      where s.household_id = p_household_id and s.week_start = v_cur_week;
    if found then
      v_set_aside := v_snap_aside;
      v_set_aside_mode := v_snap_mode;
    end if;
  end if;
  v_debt := public.debt_balance_cents(p_household_id);
  select mode, percent_bp, fixed_cents into v_mode, v_bp, v_fixed
    from public.debt_settings where household_id = p_household_id;
  if not found then
    v_rule_missing := true;
    v_rule_raw := v_debt;
  elsif v_mode = 'percent' then
    v_rule_raw := (v_base * v_bp) / 10000;
  elsif v_mode = 'fixed' then
    v_rule_raw := v_fixed;
  elsif v_mode = 'off' then
    v_rule_raw := 0;
  elsif v_mode = 'all' then
    v_rule_raw := v_debt;
  else
    raise exception 'unknown debt rule mode %', v_mode;
  end if;
  v_payment := case when v_mode = 'all' or v_rule_missing then v_debt
                    else least(v_debt, v_rule_raw, v_base) end;
  select coalesce(sum(amount_cents), 0) into v_debt_allow
    from public.debt_payments
    where household_id = p_household_id
      and source = 'allowance'
      and week_start = v_cur_week;
  select coalesce(sum(amount_cents), 0) into v_fund
    from public.fund_ledger
    where household_id = p_household_id
      and kind = 'allowance_transfer'
      and week_start = v_cur_week;
  if v_set_aside_mode = 'on' then
    return greatest(0, v_base - v_payment - greatest(greatest(0, v_set_aside), v_fund) - v_debt_allow);
  else
    return greatest(0, v_base - v_payment - v_fund - v_debt_allow);
  end if;
end;
$$;
