-- Household Budget — fund returns to Spending (Dec 6, 2026).
-- WHY (owner decision, Dec 6, 2026 ~6:13 PM EST): taking money out
-- of Extra Spending went nowhere — allocate_fund is a one-way cap
-- reduction (it writes a negative fund_ledger 'allocation' row and
-- compute-week never reads allocation entries), so the $150 removed
-- on Dec 6 left the fund ($165.81 -> $15.81) and never came back to
-- Spending. The fix is a destination choice at Take Money Out time:
-- back to Spending (this file) OR pay off debt (the existing
-- pay_debt_from_fund path in supabase/debt-fund.sql — no new server
-- code for that side).
--
-- DESIGN (fixed contract):
-- - fund_returns: one row per return, PERMANENT (never edited or
--   deleted — the same rule as temp_increases, which is what lets
--   compute-week read them live without a snapshot column). A row
--   is always stamped with the CURRENT week (Sunday, America/New_
--   York) by the RPC, so a closed week's rows can never grow after
--   the close and a live read reproduces the close exactly.
-- - return_fund_to_spending: admin-only RPC. In ONE transaction it
--   takes the household lock (same pattern as allocate_fund,
--   04-admin-rpcs.sql §2), calls allocate_fund with the positive
--   amount (fund balance check — refuses 'insufficient fund' unless
--   an override is given, which this RPC never gives — writes the
--   negative fund_ledger 'allocation' row, audits 'Extra Fund
--   spending recorded'), inserts the fund_returns row for the
--   current week, and audits 'Returned from Extra Spending to
--   Spending'. It does NOT use temp_increases (that would mislabel
--   the return as a Temporary Increase) and does NOT touch the
--   set-aside target.
-- - Engine (engine.mjs computeWeek): R (fund returns for the week)
--   covers charges AFTER base and BEFORE temp, so unspent R becomes
--   surplus (flows to debt first, then release at close — the money
--   is never lost). available = baseAvailable + T + R - C. P (the
--   debt payment) is computed from the ORIGINAL B, unaffected by R.
--   A Spending return does NOT reduce the incoming debt D (it is
--   not a debt payment); a debt payment from the fund reduces D via
--   debtPaymentsAfterClose, so the ALL payment drops and Available
--   rises by exactly the paid amount — no double-count either way.
--
-- RLS pattern follows temp_increases (live-temp-increases.sql):
-- members read their own household's rows; writes go only through
-- the RPC (admin-checked, audit-logged). No insert/update policy
-- for members, no table grant beyond SELECT.

create table if not exists fund_returns (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  week_start date not null check (extract(dow from week_start) = 0),
  amount_cents integer not null check (amount_cents > 0),
  note text not null default '',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

alter table fund_returns enable row level security;

-- Table grants (lesson from Nov 1: RLS policies alone do not grant
-- table access — authenticated needs SELECT here or every read fails
-- with "permission denied for table" before RLS is even consulted).
grant select on fund_returns to authenticated;

-- R4 (Nov 9, 2026) pattern from live-temp-increases.sql:
-- drop-before-create, so re-applying this file is idempotent.
drop policy if exists "members read own fund returns" on fund_returns;
create policy "members read own fund returns"
  on fund_returns for select
  using (household_id in (select household_id from household_members
                          where user_id = auth.uid()));

create or replace function public.return_fund_to_spending(p_household_id uuid, p_amount_cents integer, p_note text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_note text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- Same per-household lock as allocate_fund (04-admin-rpcs.sql §2)
  -- and pay_debt_from_fund (debt-fund.sql §6): a second call for
  -- the SAME household blocks here until the first commits, so two
  -- concurrent returns can never read the same stale fund balance.
  perform 1 from households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_note := 'Return to Spending' || case when p_note is null or btrim(p_note) = '' then '' else ': ' || p_note end;
  -- allocate_fund takes the same household lock (re-entrant in this
  -- transaction), checks the fund balance (refusing 'insufficient
  -- fund' — no override is passed, so the fund can never go
  -- negative through this RPC), writes the fund_ledger use row,
  -- and audits the fund spending.
  perform public.allocate_fund(p_household_id, p_amount_cents, v_note, null);
  insert into fund_returns (household_id, week_start, amount_cents, note, created_by)
    values (p_household_id, v_cur_week, p_amount_cents, coalesce(p_note, ''), auth.uid());
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Returned from Extra Spending to Spending',
            'Returned ' || p_amount_cents::text || ' cents from the Extra Spending fund to Spending for week ' || v_cur_week::text || '.');
end;
$$;
revoke execute on function public.return_fund_to_spending(uuid, integer, text) from public;
grant execute on function public.return_fund_to_spending(uuid, integer, text) to authenticated;

-- VERIFICATION (read-only, run after applying):
--   select count(*) from fund_returns; -- 0 rows, table exists
--   select conname, pg_get_constraintdef(oid) from pg_constraint
--    where conrelid = 'fund_returns'::regclass;
--   -- expect the Sunday check + the positive-amount check
--   select proname from pg_proc where proname = 'return_fund_to_spending';
