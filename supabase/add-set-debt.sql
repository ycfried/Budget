-- add-set-debt.sql — CANONICAL HOME for the manual debt
-- adjustments: add_debt / set_debt and the debt_balance_cents that
-- reads them (Dec 3, 2026 — E-F4).
--
-- PROBLEM: add_debt/set_debt write signed deltas to
-- debt_adjustments, but NO live read ever included them:
-- debt_balance_cents never read the table, and compute-week's D
-- had zero hits for debt_adjustments. A manual Add/Set was
-- invisible to every live read until the next week-close (which
-- bakes the balance into outgoing_debt_cents). Worse, add_debt /
-- set_debt compute their new balance FROM debt_balance_cents, so
-- a second adjustment in the same week started from the stale
-- base and stored a wrong balance_after_cents.
--
-- FIX: debt_balance_cents now includes adjustments in the same
-- window as the other post-close items (after the latest close,
-- up to the current week) — D = max(0, outgoing − cuts − payments
-- + adjustments) — and compute-week's D adds
-- debtAdjustmentsAfterClose over the same window. add_debt /
-- set_debt are captured here verbatim from live (they were absent
-- from the repo entirely — repo drift); their bodies are unchanged.
--
-- debt_balance_cents returns 0 when no close row exists, as
-- before: adjustments before the first close are invisible until
-- the first close bakes them in. That matches the existing
-- no-close behaviour for cuts/payments and is NOT changed here.
--
-- Grants (live): add_debt / set_debt — authenticated execute;
-- debt_balance_cents — no grants (default, called by the other
-- RPCs and by SQL, never directly by the app).
--
-- APPLY: via the supabase_sql helper, one statement per call when
-- the first result matters (§1, then §2, then §3).

-- §1. Current debt balance D, WITH manual adjustments.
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
      and source in ('extra_fund', 'clear', 'allowance')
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

-- §2. add_debt — verbatim from live (Dec 3, 2026 capture).
create or replace function public.add_debt(p_household_id uuid, p_amount_cents integer, p_note text)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_base integer;
  v_new integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  perform 1 from public.households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_base := public.debt_balance_cents(p_household_id);
  v_new := v_base + p_amount_cents;
  insert into public.debt_adjustments
    (household_id, amount_cents, balance_after_cents, kind, week_start, note, created_by)
  values (p_household_id, p_amount_cents, v_new, 'add', v_cur_week,
          left(btrim(coalesce(p_note, '')), 120), auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Carried debt increased',
          'Carried debt increased by ' || p_amount_cents::text || ' cents, from '
          || v_base::text || ' to ' || v_new::text || ' cents.'
          || case when btrim(coalesce(p_note, '')) <> '' then ' Note: ' || btrim(p_note) else '' end);
  return v_new;
end;
$$;
revoke execute on function public.add_debt(uuid, integer, text) from public;
grant execute on function public.add_debt(uuid, integer, text) to authenticated;

-- §3. set_debt — verbatim from live (Dec 3, 2026 capture).
create or replace function public.set_debt(p_household_id uuid, p_amount_cents integer, p_note text)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_base integer;
  v_new integer;
  v_delta integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents < 0 then raise exception 'amount must not be negative'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  perform 1 from public.households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_base := public.debt_balance_cents(p_household_id);
  v_delta := p_amount_cents - v_base;
  if v_delta = 0 then raise exception 'debt is already that amount'; end if;
  insert into public.debt_adjustments
    (household_id, amount_cents, balance_after_cents, kind, week_start, note, created_by)
  values (p_household_id, v_delta, p_amount_cents, 'set', v_cur_week,
          left(btrim(coalesce(p_note, '')), 120), auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Carried debt set',
          'Carried debt set to ' || p_amount_cents::text || ' cents, from '
          || v_base::text || ' cents.'
          || case when btrim(coalesce(p_note, '')) <> '' then ' Note: ' || btrim(p_note) else '' end);
  return p_amount_cents;
end;
$$;
revoke execute on function public.set_debt(uuid, integer, text) from public;
grant execute on function public.set_debt(uuid, integer, text) to authenticated;
