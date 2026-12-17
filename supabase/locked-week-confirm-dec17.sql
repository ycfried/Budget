-- Locked-week confirm (owner, Dec 17, 2026).
--
-- Changing a transaction in a locked week (35-day rule) used to
-- dead-end on the raw server refusal "week is locked: a
-- locked-week transaction cannot be changed here" — the owner hit
-- it changing the Nov 2, 2026 Nordstrom rows. Locked weeks now
-- confirm first, exactly like closed weeks: the app explains in
-- plain words that the week is locked and the change will
-- recalculate debt and spending, and Continue retries with
-- p_confirm_closed_week = true.
--
-- Server side:
--   1. week_closes.recompute_requested flags a locked week whose
--      stored close must be recomputed by the next week-close
--      walk (which then chains the corrected debt forward and
--      adjusts any already-released surplus by delta, the same
--      machinery an unlocked closed week's recompute uses).
--   2. guard_closed_week, on a confirmed change to a locked
--      week, sets that flag instead of just returning.
--   3. Every mutation RPC that takes p_confirm_closed_week and
--      hard-refuses locked weeks now refuses only when the
--      caller has NOT confirmed. The transform below rewrites
--      the live definitions in place (idempotent: a function
--      already carrying the confirm bypass is skipped), so each
--      RPC keeps its current body apart from the lock condition.
--      RPCs without a confirm flag (manual delete, force
--      restore, mark charity, tag expense) keep refusing; the
--      app shows those in plain words.
--
-- No live data is changed by this migration: the flag defaults
-- false and is only set by a future confirmed locked-week change.

alter table public.week_closes
  add column if not exists recompute_requested boolean not null default false;

create or replace function public.guard_closed_week(
  p_household_id uuid, p_week_start date, p_confirm_closed_week boolean
) returns void
language plpgsql
set search_path to 'public'
as $$
declare
  v_week_end date;
  v_now date;
  v_cur_week date;
begin
  if coalesce(p_confirm_closed_week, false) then
    -- Confirmed change to a LOCKED week (Dec 17, 2026): flag the
    -- stored close for recompute so the next week-close walk
    -- recalculates this week and chains the corrected debt
    -- forward, instead of chaining the stale stored values.
    v_now := (now() at time zone 'America/New_York')::date;
    v_cur_week := v_now - extract(dow from v_now)::int;
    if v_cur_week > p_week_start + 35 then
      update public.week_closes
         set recompute_requested = true
       where household_id = p_household_id
         and week_start = p_week_start;
    end if;
    return;
  end if;
  if public.is_week_closed(p_household_id, p_week_start) then
    v_week_end := p_week_start + 6;
    raise exception 'closed_week: week % to %', p_week_start, v_week_end;
  end if;
end;
$$;

do $$
declare
  r record;
  v_def text;
  v_new text;
begin
  for r in
    select p.oid, p.proname
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and pg_get_function_identity_arguments(p.oid) like '%p_confirm_closed_week%'
       and pg_get_functiondef(p.oid) ilike '%week is locked%'
       and pg_get_functiondef(p.oid) not ilike '%not coalesce(p_confirm_closed_week%'
  loop
    v_def := pg_get_functiondef(r.oid);
    v_new := regexp_replace(
      v_def,
      'if (v_cur_week > [^;]*\+ 35[^;]*) then',
      'if (\1) and not coalesce(p_confirm_closed_week, false) then',
      'g'
    );
    if v_new = v_def then
      raise exception 'locked-week confirm transform matched nothing in %', r.proname;
    end if;
    execute v_new;
    raise notice 'locked-week confirm bypass applied to %', r.proname;
  end loop;
end;
$$;
