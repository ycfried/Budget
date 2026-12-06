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
--       transfer credits the fund IMMEDIATELY — and it counts toward
--       the weekly set-aside target (Model B, Dec 3, 2026): it drops
--       this week's Available only by the part above the target when
--       the set-aside is on, or by the full amount when it is off.
--
-- The two new mutations are week-math mutations, so they are counted
-- in the same three places the other payment sources are — no fourth
-- mechanism:
--   * debt_balance_cents (supabase/add-set-debt.sql §1):
--     'allowance' joins ('extra_fund', 'clear') — a manual
--     allowance payment posted after the latest close reduces the
--     live balance — AND manual debt_adjustments (Add/Set) are
--     included in the same window (E-F4, Dec 3, 2026). ('surplus'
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
-- LIVE HOME: this file is the live home for
-- pay_debt_from_allowance, transfer_allowance_to_fund, and the
-- fund_ledger kind CHECK. debt_balance_cents moved to
-- supabase/add-set-debt.sql §1 (Dec 3, 2026, E-F4 — it now reads
-- debt_adjustments; the body that used to live here must NOT be
-- re-applied). Apply with supabase_sql.py, one statement per call
-- when the first result matters.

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

-- §2. Current debt balance D — MOVED (Dec 3, 2026, E-F4).
-- debt_balance_cents now lives in supabase/add-set-debt.sql §1,
-- which adds the manual debt_adjustments to the same window
-- (E-F4: Add/Set were invisible to every live read until the next
-- close). Do NOT re-apply the body that used to live here — it
-- lacks the adjustments. This file keeps pay_debt_from_allowance
-- (§3) and transfer_allowance_to_fund (§4); the balance function
-- lives there and only there.

-- §3. Pay debt from this week's allowance (admin only). Parallel
-- to pay_debt_from_fund (debt-fund.sql §6), but the money comes
-- out of the week's allowance instead of the fund — so there is no
-- allocate_fund call and no fund-balance check; the guards are the
-- remaining debt and this week's Available. The payment is refused
-- when it exceeds the remaining debt or this week's Available
-- (never silently partial, never driving Available negative).
-- The debt_payments row (source 'allowance', this week) is what
-- the three counting places read: debt_balance_cents
-- (supabase/add-set-debt.sql §1), engine.mjs
-- debtPaymentsAfterClose, and the week-close walk.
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
-- rows, so no other balance change is needed. The transfer counts
-- toward the weekly set-aside target (Model B, Dec 3, 2026 — N-F1):
-- it drops this week's Available only by the part above the target
-- when the set-aside is on (a transfer inside the target moves no
-- Available at all — the top-up shrinks by the same amount), or by
-- the full amount when the set-aside is off. Unlike the weekly
-- set-aside (which lands at the week close), there is no week-close
-- credit step: the row IS the credit. The transfer is refused when
-- it exceeds this week's Available (never driving Available
-- negative). The week-close walk nets it out of the week's earned
-- surplus, so the same dollar never ALSO flows to the fund as
-- surplus at the close. Returns the remaining Available for this
-- week, in cents.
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
  v_moved integer;
  v_target integer;
  v_mode text;
  v_live_target integer;
  v_live_mode text;
  v_new_credit integer;
  v_old_credit integer;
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
  -- N-F1 (Dec 3, 2026): return the recomputed Model B Available,
  -- not p_available - amount. Under Model B a transfer counts
  -- toward the weekly set-aside target, so Available drops only by
  -- the part of the transfer above the target: the deduction is
  -- max(target, moved) + debt-from-allowance, so the drop is
  -- max(target, moved_new) - max(target, moved_old). When the mode
  -- is off the deduction is just the outflows, so the drop is the
  -- full amount. p_available_cents is the Available BEFORE this
  -- transfer (compute-week, with moved_old); v_moved below already
  -- includes this transfer (inserted above).
  select coalesce(sum(amount_cents), 0) into v_moved
    from public.fund_ledger
   where household_id = p_household_id
     and kind = 'allowance_transfer' and week_start = v_cur_week;
  -- Target/mode: this week's snapshot row wins when present (same
  -- precedence as compute-week), else the live household values.
  -- A no-row SELECT INTO nulls the variables, so the live read is
  -- FOUND-guarded, and a NULL snapshot column falls back to live
  -- exactly as compute-week does (snapshot value wins only when
  -- non-null).
  select s.set_aside_cents, s.mode into v_target, v_mode
    from public.set_aside_week_snapshots s
   where s.household_id = p_household_id and s.week_start = v_cur_week;
  if not found or v_target is null or v_mode is null then
    select h.weekly_set_aside_cents, h.weekly_set_aside_mode into v_live_target, v_live_mode
      from public.households h where h.id = p_household_id;
    if v_target is null then v_target := v_live_target; end if;
    if v_mode is null then v_mode := v_live_mode; end if;
  end if;
  -- Dec 5, 2026 — reconcile the week's set-aside credit row (Model B
  -- invariant: the fund holds max(target, transfers) for the week,
  -- never the sum). week-close writes the credit when the week opens,
  -- from the transfers made SO FAR — a manual transfer tapped AFTER
  -- the week opened would otherwise stack on top of the full credit
  -- (week opens with a $75 credit, $50 moved by hand → the fund
  -- would hold $125 against a $75 target, and the close of THIS week
  -- credits the NEXT week, so nothing would ever reconcile it back).
  -- The credit row is SET to max(0, target − transfers) — the same
  -- set-semantics as week-close's upsert_set_aside_credit, never an
  -- add — so a re-run or a second transfer converges on the same
  -- total. When the mode is off the credit is 0. Only an EXISTING
  -- row is touched: the close owns creating the row, and no $0 row
  -- is ever inserted here. The transfer itself is untouched — only
  -- the automatic credit shrinks, so the manual move stays in the
  -- fund and the week's total stays max(target, transfers). v_moved
  -- above already includes this transfer (inserted first).
  if coalesce(v_mode, 'on') = 'on' then
    v_new_credit := greatest(0, coalesce(v_target, 0) - v_moved);
  else
    v_new_credit := 0;
  end if;
  select amount_cents into v_old_credit
    from public.fund_ledger
   where household_id = p_household_id
     and kind = 'set_aside' and week_start = v_cur_week;
  if found and v_old_credit <> v_new_credit then
    update public.fund_ledger set amount_cents = v_new_credit
     where household_id = p_household_id
       and kind = 'set_aside' and week_start = v_cur_week;
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Weekly set-aside adjusted',
            'Weekly set-aside for week ' || v_cur_week::text || ' adjusted from ' || v_old_credit::text || ' cents to ' || v_new_credit::text || ' cents (manual transfers count toward the weekly target).');
  end if;
  if coalesce(v_mode, 'on') = 'on' then
    return p_available_cents
      - (greatest(coalesce(v_target, 0), v_moved)
         - greatest(coalesce(v_target, 0), v_moved - p_amount_cents));
  else
    return p_available_cents - p_amount_cents;
  end if;
end;
$$;
revoke execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) from public;
grant execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) to authenticated;
