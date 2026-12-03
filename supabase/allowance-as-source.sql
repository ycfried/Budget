-- Allowance as a funding source (owner, Dec 2, 2026 — two new
-- buttons, both riding the same TestFlight push as the Dec 2 batch):
--
--   (1) "Pay from Allowance" on the debt (Overspent Past) card: pay
--       the carried debt down from THIS WEEK'S allowance, not just
--       from the Extra Spending fund. The money leaves the week's
--       allowance (Available drops by the amount) and the debt drops
--       by the same amount.
--   (2) "Add from Allowance" on the Extra Spending card: a ONE-TIME
--       allowance -> fund transfer. Unlike the weekly set-aside
--       (which lands in the fund at the week close), a one-time
--       transfer credits the fund IMMEDIATELY and drops this week's
--       Available immediately.
--
-- The two new mutations are week-math mutations, so they are counted
-- in the same three places the other payment sources are — no fourth
-- mechanism:
--   * debt_balance_cents (§2 below): 'allowance' joins
--     ('extra_fund', 'clear') — a manual allowance payment posted
--     after the latest close reduces the live balance. ('surplus'
--     stays excluded: it is already inside the close that recorded
--     it.)
--   * engine.mjs debtPaymentsAfterClose + the week-close walk's
--     debtPaymentsByWeek: 'allowance' joins ('extra_fund', 'clear')
--     there too, so the payment reduces the incoming debt for later
--     weeks and the walk's chain.
--   * compute-week's Available: this week's allowance outflows (an
--     'allowance' debt payment + an 'allowance_transfer' fund credit
--     dated this week) are deducted from baseAvailable and
--     available, exactly like the weekly set-aside.
-- And the week-close walk nets each week's allowance outflows out
-- of that week's earned surplus (the same netting the set-aside
-- gets), so a dollar that already left the allowance for debt or
-- for the fund never ALSO flows to the fund as surplus at the
-- close.
--
-- THE AVAILABLE GUARD (why it takes a parameter): the exact
-- Available figure lives in compute-week (the Edge Function — the
-- full charge walk with linked/unlinked refunds, splits and late
-- charges has no SQL mirror and must never be reimplemented in
-- SQL, where it would drift). The app therefore passes the
-- Available it just read from compute-week as p_available_cents,
-- and the RPC refuses when the amount exceeds it. The server
-- ALSO enforces two authoritative ceilings it CAN compute from
-- tables (§0 helper): the remaining debt, and the week's
-- allowance capacity (base less the effective rule payment less
-- the set-aside less allowance already out this week). A stale
-- client figure can therefore only move Available a little, never
-- overpay the debt or exceed the week's total allowance money —
-- and the week math itself is self-correcting (the close floors
-- surplus at 0, the debt is genuinely reduced).
--
-- LIVE HOME: this file is the live home for debt_balance_cents
-- (superseding debt-fund.sql §4 — do NOT re-apply that file's
-- version), pay_debt_from_allowance, transfer_allowance_to_fund,
-- and the fund_ledger kind CHECK. Apply with supabase_sql.py, one
-- statement per call when the first result matters.

-- §0. The week's allowance capacity, in cents: the base allowance
-- less the effective weekly debt payment less MAX(weekly set-aside,
-- one-time fund transfers this week) less manual allowance debt
-- payments this week — Model B (Dec 3, 2026): the set-aside is the
-- WEEKLY TARGET and manual "Add from Allowance" transfers count
-- toward it, so the fund gets max(set-aside, transfers), NOT
-- set-aside PLUS transfers (the Model A stacking this comment used
-- to describe, which refused legitimate transfers once the manual
-- moves approached the set-aside). When the set-aside mode is 'off'
-- the target is paused and only the transfers count. The set-aside
-- amount + mode in effect are the WEEK-START snapshot when one
-- exists (set_aside_week_snapshots), else the live household values.
-- The effective payment mirrors
-- DebtRule.paymentCents (app) / engine.mjs debtRulePayment +
-- computeWeek: percent floors, fixed is the amount, off is zero,
-- ALL is the whole remaining debt, and a missing rule row is the
-- old behaviour (the payment is the whole debt). This is a
-- CEILING, not the Available figure — charges and temp increases
-- still move Available below it, which is why the RPCs also take
-- p_available_cents from compute-week.
CREATE OR REPLACE FUNCTION public.week_allowance_capacity_cents(p_household_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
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
$function$;

-- §1. fund_ledger kind 'allowance_transfer' (drop + re-add the
-- check with the new value; existing kinds are unchanged —
-- same pattern as restoration-snapshots.sql §6).
alter table public.fund_ledger drop constraint if exists fund_ledger_kind_check;
alter table public.fund_ledger add constraint fund_ledger_kind_check
  check (kind in ('release', 'allocation', 'override_allocation', 'adjustment', 'reversal', 'restoration', 'set_aside', 'allowance_transfer'));

-- §1b. debt_payments source 'allowance' (drop + re-add the check
-- with the new value; existing sources are unchanged). WITHOUT
-- this, pay_debt_from_allowance's INSERT fails on the CHECK —
-- caught by the PH2 fixture on Dec 2, 2026, before any app tap:
-- the original §1 only extended the fund_ledger CHECK and missed
-- this one (debt-fund.sql:98).
alter table public.debt_payments drop constraint if exists debt_payments_source_check;
alter table public.debt_payments add constraint debt_payments_source_check
  check (source in ('extra_fund', 'surplus', 'clear', 'allowance'));

-- §2. Current debt balance D (supersedes debt-fund.sql §4 — that
-- file's version must NOT be re-applied): the latest close's
-- outgoing debt, minus restoration cuts and extra_fund / clear /
-- allowance payments posted after that close's week and up to the
-- current week. 'surplus' payments are NOT subtracted here — they
-- are already inside the close that recorded them.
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
      and source in ('extra_fund', 'clear', 'allowance')
      and week_start > v_close_week and week_start <= v_cur_week;
  return greatest(0, v_outgoing - v_cuts - v_payments);
end;
$$;

-- §3. Pay debt from this week's allowance (admin only). Parallel
-- to pay_debt_from_fund (debt-fund.sql §6), but the money comes
-- out of the week's allowance instead of the fund — so there is no
-- allocate_fund call and no fund-balance check; the guards are the
-- remaining debt and this week's Available. The payment is refused
-- when it exceeds the remaining debt or this week's Available
-- (never silently partial, never driving Available negative).
-- The debt_payments row (source 'allowance', this week) is what
-- the three counting places read: debt_balance_cents (§2),
-- engine.mjs debtPaymentsAfterClose, and the week-close walk.
-- Returns the remaining debt in cents.
create or replace function public.pay_debt_from_allowance(
  p_household_id uuid, p_amount_cents integer, p_note text, p_available_cents integer)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_debt integer;
  v_capacity integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if p_available_cents is null then raise exception 'available figure missing: pass this week''s Available from compute-week'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  perform 1 from households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_debt := public.debt_balance_cents(p_household_id);
  if v_debt <= 0 then raise exception 'there is no debt to pay'; end if;
  if p_amount_cents > v_debt then
    raise exception 'amount exceeds remaining debt: % cents', v_debt;
  end if;
  if p_amount_cents > p_available_cents then
    raise exception 'amount exceeds this week''s available allowance: % cents', p_available_cents;
  end if;
  v_capacity := public.week_allowance_capacity_cents(p_household_id);
  if p_amount_cents > v_capacity then
    raise exception 'amount exceeds this week''s allowance after the repayment rule and set-aside: % cents', v_capacity;
  end if;
  insert into public.debt_payments (household_id, amount_cents, source, week_start, note, created_by)
  values (p_household_id, p_amount_cents, 'allowance', v_cur_week, coalesce(p_note, ''), auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Debt payment from Allowance',
          'Paid ' || p_amount_cents::text || ' cents toward the carried debt from this week''s allowance.');
  return v_debt - p_amount_cents;
end;
$$;
revoke execute on function public.pay_debt_from_allowance(uuid, integer, text, integer) from public;
grant execute on function public.pay_debt_from_allowance(uuid, integer, text, integer) to authenticated;

-- §4. One-time transfer from this week's allowance to the Extra
-- Spending fund (admin only). The fund_ledger row (kind
-- 'allowance_transfer', positive, this week) credits the fund
-- IMMEDIATELY — FundSummary.available is the sum of all ledger
-- rows, so no other balance change is needed — and compute-week
-- deducts it from this week's Available immediately. Unlike the
-- weekly set-aside (which lands at the week close), there is no
-- week-close credit step: the row IS the credit. The transfer is
-- refused when it exceeds this week's Available (never driving
-- Available negative). The week-close walk nets it out of the
-- week's earned surplus, so the same dollar never ALSO flows to
-- the fund as surplus at the close. Returns the remaining
-- Available for this week, in cents.
create or replace function public.transfer_allowance_to_fund(
  p_household_id uuid, p_amount_cents integer, p_note text, p_available_cents integer)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_capacity integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if p_available_cents is null then raise exception 'available figure missing: pass this week''s Available from compute-week'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  perform 1 from households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  if p_amount_cents > p_available_cents then
    raise exception 'amount exceeds this week''s available allowance: % cents', p_available_cents;
  end if;
  v_capacity := public.week_allowance_capacity_cents(p_household_id);
  if p_amount_cents > v_capacity then
    raise exception 'amount exceeds this week''s allowance after the repayment rule and set-aside: % cents', v_capacity;
  end if;
  insert into public.fund_ledger (household_id, kind, amount_cents, week_start, note, created_by)
  values (p_household_id, 'allowance_transfer', p_amount_cents, v_cur_week, coalesce(p_note, ''), auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Allowance transferred to Extra Spending',
          'Transferred ' || p_amount_cents::text || ' cents from this week''s allowance to the Extra Spending fund.');
  return p_available_cents - p_amount_cents;
end;
$$;
revoke execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) from public;
grant execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) to authenticated;
