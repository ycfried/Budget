-- fund-ledger-set-aside-unique.sql — DB guard against a double
-- set-aside credit row (Dec 3, 2026 — N-F6).
--
-- PROBLEM: week-close's set-aside credit was a maybeSingle() read
-- followed by an insert/update, and fund_ledger had no unique index
-- beyond the PK. Two concurrent week-close runs could both read
-- "no row" and both insert; the next run's maybeSingle() would then
-- error (PGRST116), check() throws, and week-close fails for that
-- household until manual cleanup. The surplus_releases path has
-- explicit concurrent-run hardening; this one did not. (Pre-existing
-- in shape — Model A had the same maybeSingle+insert — but the
-- redesign's reconcile-update path now depends on it.)
--
-- FIX (two halves, both in this file):
--   1. A unique PARTIAL index on fund_ledger for set-aside rows
--      (household_id, week_start) WHERE kind = 'set_aside'. Partial
--      on purpose: other kinds legitimately repeat in a week (two
--      'allowance_transfer' rows in one week are normal — the N-F1
--      audit case has two $50 transfers), so a full unique index on
--      (household_id, kind, week_start) would be a regression.
--      Verified before applying: 0 duplicate (household, week_start,
--      kind='set_aside') rows exist live, so the index builds clean.
--   2. upsert_set_aside_credit(): the week-close credit now goes
--      through this helper, which issues a real
--      INSERT ... ON CONFLICT (household_id, week_start)
--      WHERE kind = 'set_aside' DO UPDATE. NOTE on the shape: the
--      Edge Function cannot use PostgREST upsert({ onConflict })
--      here — Postgres refuses ON CONFLICT (household_id, week_start)
--      against a partial index without the matching WHERE predicate
--      (42P10, verified Dec 3, 2026 on a scratch table), and
--      PostgREST cannot express that predicate. The helper is the
--      upsert; week-close calls it via supabaseAdmin.rpc.
--      Returns action 'inserted' | 'updated' | 'unchanged' plus the
--      pre-existing amount (for the audit-log message; NULL on
--      insert, and NULL when a concurrent run inserted first — the
--      money is still exactly right, only the message loses its
--      from-amount). A top-up of 0 with no existing row inserts
--      nothing ('unchanged'), preserving the old maybeSingle
--      behaviour; a top-up of 0 WITH an existing row reconciles it
--      down to 0, as before.
--
-- APPLY: via the supabase_sql helper (one file, idempotent), then
-- deploy the week-close change that calls it (same push). Verify:
-- a duplicate insert attempt is rejected/upserted (no second row).

create unique index if not exists fund_ledger_set_aside_week_unique
  on public.fund_ledger (household_id, week_start)
  where kind = 'set_aside';

create or replace function public.upsert_set_aside_credit(
  p_household_id uuid, p_week_start date, p_amount_cents integer, p_note text, p_created_by uuid)
returns table (action text, old_amount_cents integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_old integer;
  v_action text;
begin
  if p_amount_cents is null or p_amount_cents < 0 then
    raise exception 'set-aside credit must not be negative';
  end if;
  select amount_cents into v_old
    from public.fund_ledger
   where household_id = p_household_id
     and kind = 'set_aside'
     and week_start = p_week_start;
  -- No row and a 0 top-up: nothing to credit (preserves the old
  -- maybeSingle behaviour — no $0 row is ever inserted).
  if v_old is null and p_amount_cents = 0 then
    action := 'unchanged';
    old_amount_cents := null;
    return next;
    return;
  end if;
  -- Same amount already stored: no write, no audit noise.
  if v_old is not null and v_old = p_amount_cents then
    action := 'unchanged';
    old_amount_cents := v_old;
    return next;
    return;
  end if;
  -- The upsert: a concurrent run that read "no row" at the same
  -- moment blocks on the partial unique index, then updates instead
  -- of inserting a second row. No duplicate can ever exist.
  insert into public.fund_ledger (household_id, kind, amount_cents, week_start, note, created_by)
  values (p_household_id, 'set_aside', p_amount_cents, p_week_start, p_note, p_created_by)
  on conflict (household_id, week_start) where kind = 'set_aside'
  do update set amount_cents = excluded.amount_cents
  returning (case when xmax = 0 then 'inserted' else 'updated' end) into v_action;
  action := v_action;
  old_amount_cents := v_old;
  return next;
end;
$$;
revoke execute on function public.upsert_set_aside_credit(uuid, date, integer, text, uuid) from public;
revoke execute on function public.upsert_set_aside_credit(uuid, date, integer, text, uuid) from authenticated;
revoke execute on function public.upsert_set_aside_credit(uuid, date, integer, text, uuid) from anon;
grant execute on function public.upsert_set_aside_credit(uuid, date, integer, text, uuid) to service_role;
