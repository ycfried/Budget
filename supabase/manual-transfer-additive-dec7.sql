-- Manual transfers are ADDITIONAL to the weekly set-aside target
-- (owner, Dec 7, 2026 — reversal of Model B's "counts toward
-- target" rule, Dec 3, 2026, and the Dec 5 reconcile).
--
-- The bug: under Model B a manual "Add from Allowance" transfer
-- counted toward the $75 weekly set-aside target, which was already
-- deducted from the allowance. A within-target $50 transfer
-- therefore reduced the allowance by $0 (the RPC returned
-- p_available unchanged, and the set-aside credit row was
-- reconciled down $75 -> $25, so the fund held max(target,
-- transfers) = $75, not $125). The owner saw a green "$50 added"
-- toast while neither the allowance nor the fund moved.
--
-- The new rule: a manual transfer is money moved on top of the
-- target. The fund holds target + transfers for the week, and the
-- allowance is reduced by target + transfers. The three counting
-- places change together so they agree:
--   (1) transfer_allowance_to_fund (below) — no more set-aside
--       credit reconcile; returns p_available - amount, full
--       deduction, in both modes.
--   (2) week_allowance_capacity_cents (below) — mode 'on' is now
--       base - payment - set-aside - transfers - debt-from-allowance
--       (additive), not base - payment - max(set-aside, transfers).
--   (3) compute-week/index.ts (same PR) — Available deducts the
--       full set-aside target PLUS the transfers.
--   (4) week-close/index.ts (same PR) — the close credits the
--       FULL target for the new week and nets the FULL target
--       from the surplus, so the close agrees with (3) and the
--       fund reaches target + transfers instead of max(...).
--
-- This file SUPERSEDES the definitions in
-- supabase/allowance-as-source.sql (§4 transfer_allowance_to_fund,
-- incl. the Dec 5 reconcile block) and
-- supabase/set-aside-redesign.sql + supabase/allowance-as-source.sql
-- (§1 week_allowance_capacity_cents, Model B max). Those files are
-- left untouched as history; this file is the current truth.
-- Apply after merge with supabase_sql.py (or psql); the Edge
-- Function changes in this PR deploy via GitHub integration.

-- §1. One-time transfer from this week's allowance to the Extra
-- Spending fund (admin only). The fund_ledger row (kind
-- 'allowance_transfer', positive, this week) credits the fund
-- IMMEDIATELY — FundSummary.available is the sum of all ledger
-- rows, so no other balance change is needed. The transfer is
-- ADDITIONAL to the weekly set-aside target (owner, Dec 7, 2026):
-- it drops this week's Available by the FULL amount in both
-- modes, and the set-aside credit row is left alone — the
-- week-close credits the full target for the week, so the fund
-- holds target + transfers. The transfer is refused when it
-- exceeds this week's Available (never driving Available
-- negative). The week-close walk nets it out of the week's earned
-- surplus, so the same dollar never ALSO flows to the fund as
-- surplus at the close. Returns the remaining Available for this
-- week, in cents.
CREATE OR REPLACE FUNCTION public.transfer_allowance_to_fund(p_household_id uuid, p_amount_cents integer, p_note text, p_available_cents integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- Dec 7, 2026 — manual transfers are ADDITIONAL to the set-aside
  -- target (owner reversal of Model B N-F1). The transfer drops
  -- Available by the full amount in both modes: the set-aside
  -- target is deducted separately by compute-week / the capacity
  -- function, and the set-aside credit row is never reconciled
  -- down here — week-close credits the full target, so the fund
  -- holds target + transfers for the week.
  return p_available_cents - p_amount_cents;
end;
$function$;
revoke execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) from public;
grant execute on function public.transfer_allowance_to_fund(uuid, integer, text, integer) to authenticated;

-- §2. week_allowance_capacity_cents, additive (owner, Dec 7, 2026):
-- the capacity is the base less the debt payment less the
-- set-aside target less the fund transfers already made less the
-- debt payments already made from the allowance. Manual transfers
-- are ADDITIONAL to the target — not max(set-aside, transfers)
-- (Model B, Dec 3, 2026, which let a within-target transfer
-- through at zero cost to the allowance). The set-aside + mode
-- come from this week's snapshot when one exists (locked at week
-- open), else the live household values; when the mode is off
-- there is no automatic set-aside, so only the transfers already
-- made count. Guards both transfer_allowance_to_fund and
-- pay_debt_from_allowance.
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
    return greatest(0, v_base - v_payment - greatest(0, v_set_aside) - v_fund - v_debt_allow);
  else
    return greatest(0, v_base - v_payment - v_fund - v_debt_allow);
  end if;
end;
$function$;
