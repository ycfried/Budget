-- =====================================================================
-- Closed-Week Guard — shared helper (Dec 3, 2026; owner-approved).
-- Spec: CLOSED_WEEK_GUARD_SPEC.md (v1).
--
-- PROBLEM: changing a transaction in a week that already closed
-- ripples through the week-close walk into today's debt and spending
-- balances. The walk builds candidate weeks from ALL transactions +
-- closes and recomputes/upserts every week from the earliest forward,
-- so a 2-week-old change moves current balances silently.
--
-- DESIGN (confirm-first, NOT a hard block): legitimate fixes to
-- closed weeks must stay possible, so the guard asks first instead
-- of refusing. Each guarded RPC gains p_confirm_closed_week boolean
-- DEFAULT false. When the mutation touches a closed week and the
-- flag is false, the RPC does NOT apply the change and raises
--   closed_week: week <week_start> to <week_end>
-- (a distinct, substring-matchable token — the app maps it the same
-- way it maps "week is locked"). When the flag is true, the change
-- applies normally; the week-close walk then recomputes, which is
-- the accepted consequence.
--
-- DEFINITIONS (same week math as the locked-week checks elsewhere):
--   * Open week: week_start = current Sunday (America/New_York).
--     No guard — changes here are expected and immediate.
--   * Closed week: week_start < current week_start AND a week_closes
--     row exists for (household_id, week_start).
--   * Locked week: 28+ days after its end. Already frozen (late
--     adjustments + server refusals in the mutation RPCs). UNCHANGED
--     by this file — the locked-week check still runs FIRST inside
--     each RPC, so a locked week keeps its existing refusal and the
--     closed-week error can never fire for it.
--
-- GUARDED RPCs (v1): reclassify_transaction, exclude_transaction,
-- restore_transaction, link_refund, unlink_refund,
-- resolve_duplicate_candidate (merge branch only — 'separate' changes
-- no transaction rows and is never guarded). NOT in v1: expense
-- amount/frequency changes, merchant-rename kind changes.
--
-- SEQUENCING — DO NOT APPLY LIVE ALONE. The server half must ship
-- together with the app half (which passes p_confirm_closed_week
-- after the user confirms): without the app, the server would start
-- refusing closed-week changes the app cannot confirm. Apply order
-- at deploy time: this file FIRST, then the four edited canonical
-- files (refund-classification-income-kind.sql,
-- n4-pre-exclusion-state.sql, refund-linking.sql,
-- merge-carry-state.sql) — each holds its own DROP + CREATE for the
-- re-signed RPC.
-- =====================================================================

-- ---------------------------------------------------------------------
-- is_week_closed(p_household_id, p_week_start) returns boolean
--   True when the week has ended (week_start < current week_start,
--   Sunday start, America/New_York — the same computation as the
--   locked-week checks) AND a week_closes row exists for it.
-- ---------------------------------------------------------------------
create or replace function public.is_week_closed(p_household_id uuid, p_week_start date)
returns boolean
language sql
stable
set search_path = public
as $$
  select p_week_start < ((now() at time zone 'America/New_York')::date
    - extract(dow from (now() at time zone 'America/New_York')::date)::int)
    and exists (select 1 from public.week_closes
                 where household_id = p_household_id
                   and week_start = p_week_start);
$$;
revoke execute on function public.is_week_closed(uuid, date) from public;
grant execute on function public.is_week_closed(uuid, date) to authenticated;

-- ---------------------------------------------------------------------
-- guard_closed_week(p_household_id, p_week_start, p_confirm_closed_week)
-- returns void
--   No-op when confirmed, or when the week is not closed. Otherwise
--   raises 'closed_week: week <start> to <end>' (week_end = start+6,
--   the Saturday the app's confirmation copy names). The message
--   carries the distinct token 'closed_week' plus both ISO dates so
--   the app can show the week range without a second lookup.
-- ---------------------------------------------------------------------
create or replace function public.guard_closed_week(p_household_id uuid, p_week_start date, p_confirm_closed_week boolean)
returns void
language plpgsql
set search_path = public
as $$
declare
  v_week_end date;
begin
  if coalesce(p_confirm_closed_week, false) then return; end if;
  if public.is_week_closed(p_household_id, p_week_start) then
    v_week_end := p_week_start + 6;
    raise exception 'closed_week: week % to %', p_week_start, v_week_end;
  end if;
end;
$$;
revoke execute on function public.guard_closed_week(uuid, date, boolean) from public;
grant execute on function public.guard_closed_week(uuid, date, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- guard_closed_weeks(p_household_id, p_week_start_a, p_week_start_b,
--   p_confirm_closed_week) returns void
--   Two-week variant for mutations that touch two rows' weeks
--   (link/unlink refund, duplicate merge). Checks the EARLIER week
--   first, so the error names the earliest closed week — the week
--   the week-close walk starts recomputing from. Either week may be
--   NULL (e.g. unlink when the purchase row is gone); a NULL week
--   is skipped.
-- ---------------------------------------------------------------------
create or replace function public.guard_closed_weeks(p_household_id uuid, p_week_start_a date, p_week_start_b date, p_confirm_closed_week boolean)
returns void
language plpgsql
set search_path = public
as $$
begin
  if coalesce(p_confirm_closed_week, false) then return; end if;
  if p_week_start_a is not null and p_week_start_b is not null then
    if p_week_start_a <= p_week_start_b then
      perform public.guard_closed_week(p_household_id, p_week_start_a, false);
      perform public.guard_closed_week(p_household_id, p_week_start_b, false);
    else
      perform public.guard_closed_week(p_household_id, p_week_start_b, false);
      perform public.guard_closed_week(p_household_id, p_week_start_a, false);
    end if;
  elsif p_week_start_a is not null then
    perform public.guard_closed_week(p_household_id, p_week_start_a, false);
  elsif p_week_start_b is not null then
    perform public.guard_closed_week(p_household_id, p_week_start_b, false);
  end if;
end;
$$;
revoke execute on function public.guard_closed_weeks(uuid, date, date, boolean) from public;
grant execute on function public.guard_closed_weeks(uuid, date, date, boolean) to authenticated;

-- =====================================================================
-- VERIFICATION (read-only; run after applying, on test data):
--   -- Closed week (PH2 fixture: a week_closes row for 2026-11-08):
--   select public.is_week_closed('3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55', '2026-11-08');  -- true
--   -- Open week (current week, 2026-11-29):
--   select public.is_week_closed('3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55', '2026-11-29');  -- false
--   -- Guard raises with the week range when not confirmed:
--   select public.guard_closed_week('3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55', '2026-11-08', false);
--   -- expect: ERROR closed_week: week 2026-11-08 to 2026-11-14
--   -- Confirmed (or open week) is a no-op:
--   select public.guard_closed_week('3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55', '2026-11-08', true);   -- ok
--   select public.guard_closed_week('3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55', '2026-11-29', false);  -- ok
-- =====================================================================
