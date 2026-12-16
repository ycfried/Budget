-- STAGE — automatic money movement notices (owner, Dec 15, 2026).
--
-- OWNER RULE: whenever an automatic money event happens — surplus
-- release/move, debt payment, set-aside move, fund return, late
-- adjustment, shortfall cover — Home shows a banner, and tapping it
-- opens a popup saying what happened, the amount, from/to, and the
-- week, with options to change the destination / edit / stop future
-- occurrences (the relevant rule setting) and to dismiss. No silent
-- moves. No $0 notices. Dismissal is respected and never resurrects.
--
-- AUDIT (Dec 15, 2026): surplus releases already write
-- surplus_notices and late charges already write
-- late_charge_notices, each with its own Home banner. The gaps were
-- the weekly debt payment (week_closes.debt_payment_cents), the
-- weekly set-aside credit (fund_ledger kind 'set_aside'), fund
-- returns applied to a week (fund_returns), and the shortfall-cover
-- portion of a surplus release (surplus_notices.shortfall_cents,
-- named only when nothing reached a destination).
--
-- DESIGN: one unified, visibility-only table. No money math changes,
-- no week-close/compute-week change. sync_money_move_notices derives
-- notice rows from the authoritative source rows above; the app calls
-- it best-effort on Home load, then reads undismissed rows and groups
-- them by week into ONE banner/popup per week (routine weekly moves
-- must not spam, but every move is still listed). Derivation is
-- idempotent: unique (household_id, event_key) + ON CONFLICT DO
-- NOTHING, so a dismissed notice can never be recreated by a later
-- sync. Amount is part of the key for recomputed sources (debt
-- payment, set-aside, surplus): if the amount genuinely changes, that
-- is a new move and earns a new notice; the same amount never does.
--
-- FLOOD GUARD: the newly-covered kinds derive only from recent
-- source rows (28 days), so the first sync does not banner a year of
-- history. Surplus/late mirrors follow their existing banners: every
-- undismissed source notice mirrors, however old, because it already
-- banners today. $0 is suppressed everywhere (amount check + WHERE).
--
-- Dismissing a mirrored surplus/late notice also dismisses its source
-- row, so an older app version cannot resurrect it. A Tzedaka surplus
-- credit is unaffected (the app sums ALL surplus notices, dismissed
-- or not).
--
-- Additive only; re-running is safe. Apply via the Supabase SQL
-- editor / SQL helper, in full.

create table if not exists public.money_move_notices (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  event_key text not null,
  kind text not null check (kind in (
    'surplus', 'shortfall_cover', 'debt_payment',
    'set_aside', 'fund_return', 'late_adjustment')),
  week_start date not null,
  amount_cents int not null check (amount_cents <> 0),
  from_name text not null,
  to_name text not null,
  detail jsonb not null default '{}'::jsonb,
  source_id uuid,
  created_at timestamptz not null default now(),
  dismissed_at timestamptz,
  dismissed_by uuid,
  unique (household_id, event_key)
);
create index if not exists money_move_notices_household_idx
  on public.money_move_notices (household_id, dismissed_at, week_start desc);

alter table public.money_move_notices enable row level security;
drop policy if exists "members read own money move notices" on public.money_move_notices;
create policy "members read own money move notices"
  on public.money_move_notices for select
  using (household_id in (select household_id from public.household_members where user_id = auth.uid()));
grant select on public.money_move_notices to authenticated;
grant select, insert, update, delete on public.money_move_notices to service_role;

-- Derive notices from the authoritative source rows. Any household
-- member may sync (visibility only; it moves no money). Returns how
-- many notices were newly created.
create or replace function public.sync_money_move_notices(p_household_id uuid)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_inserted int := 0;
  v_n int := 0;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;

  -- Surplus release/move (mirror of surplus_notices).
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'surplus:' || week_start || ':' || amount_cents || ':' || destination,
         'surplus', week_start, amount_cents,
         'Weekly leftover', destination_name,
         jsonb_build_object(
           'destination', destination,
           'destination_fund_id', destination_fund_id,
           'surplus_cents', surplus_cents,
           'shortfall_cents', shortfall_cents,
           'fell_back', fell_back,
           'fallback_reason', fallback_reason),
         id
    from surplus_notices
   where household_id = p_household_id
     and dismissed_at is null
     and amount_cents > 0
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  -- Shortfall cover: the part of a surplus that covered the Extra
  -- Spending shortfall before anything reached a destination.
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'shortfall_cover:' || week_start || ':' || shortfall_cents,
         'shortfall_cover', week_start, shortfall_cents,
         'Weekly leftover', 'Extra Spending shortfall',
         jsonb_build_object('surplus_cents', surplus_cents),
         id
    from surplus_notices
   where household_id = p_household_id
     and dismissed_at is null
     and shortfall_cents > 0
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  -- Late adjustment (mirror of late_charge_notices). Amount is the
  -- late charges that arrived; the before/after figures ride in
  -- detail for the popup wording.
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'late:' || id,
         'late_adjustment', week_start,
         coalesce((select sum((c ->> 'amount_cents')::int)
                     from jsonb_array_elements(late_charges) c), 0),
         'Closed week', 'Debt and allowance',
         jsonb_build_object(
           'old_outgoing_debt_cents', old_outgoing_debt_cents,
           'new_outgoing_debt_cents', new_outgoing_debt_cents,
           'old_surplus_cents', old_surplus_cents,
           'new_surplus_cents', new_surplus_cents,
           'debt_payment_before_cents', debt_payment_before_cents,
           'debt_payment_after_cents', debt_payment_after_cents,
           'late_charges', late_charges),
         id
    from late_charge_notices
   where household_id = p_household_id
     and dismissed_at is null
     and coalesce((select sum((c ->> 'amount_cents')::int)
                     from jsonb_array_elements(late_charges) c), 0) > 0
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  -- Weekly debt payment taken from the allowance (snapshot on the
  -- week's close). Recent closes only — no history flood.
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'debt_payment:' || week_start || ':' || debt_payment_cents,
         'debt_payment', week_start, debt_payment_cents,
         'Weekly allowance', 'Debt',
         '{}'::jsonb, id
    from week_closes
   where household_id = p_household_id
     and coalesce(debt_payment_cents, 0) > 0
     and coalesce(updated_at, created_at) > now() - interval '28 days'
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  -- Weekly set-aside moved to Extra Spending (the fund_ledger credit
  -- keyed by week). Recent weeks only.
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'set_aside:' || week_start || ':' || amount_cents,
         'set_aside', week_start, amount_cents,
         'Weekly allowance', 'Extra Spending',
         '{}'::jsonb, id
    from fund_ledger
   where household_id = p_household_id
     and kind = 'set_aside'
     and amount_cents > 0
     and week_start is not null
     and week_start >= current_date - 28
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  -- Fund return applied to a week's Spending. Recent rows only.
  insert into money_move_notices
    (household_id, event_key, kind, week_start, amount_cents, from_name, to_name, detail, source_id)
  select household_id,
         'fund_return:' || id,
         'fund_return', week_start, amount_cents,
         'Extra Spending', 'Spending',
         jsonb_build_object('note', note), id
    from fund_returns
   where household_id = p_household_id
     and amount_cents > 0
     and created_at > now() - interval '28 days'
  on conflict (household_id, event_key) do nothing;
  get diagnostics v_n = row_count; v_inserted := v_inserted + v_n;

  return v_inserted;
end;
$$;
revoke execute on function public.sync_money_move_notices(uuid) from public;
grant execute on function public.sync_money_move_notices(uuid) to authenticated;

-- Dismiss one week's group (or any set) at once. Any household
-- member — it only hides a notification, not a money action.
-- Mirrored surplus/late source rows are dismissed too, so no older
-- surface can resurrect them. Idempotent.
create or replace function public.dismiss_money_move_notices(p_notice_ids uuid[])
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if exists (
    select 1 from money_move_notices n
     where n.id = any (p_notice_ids)
       and not exists (select 1 from household_members m
                        where m.household_id = n.household_id
                          and m.user_id = auth.uid())
  ) then
    raise exception 'not a household member';
  end if;

  update surplus_notices s set dismissed_at = now()
   where s.dismissed_at is null
     and s.id in (select source_id from money_move_notices
                   where id = any (p_notice_ids)
                     and kind in ('surplus', 'shortfall_cover')
                     and source_id is not null);
  update late_charge_notices l set dismissed_at = now()
   where l.dismissed_at is null
     and l.id in (select source_id from money_move_notices
                   where id = any (p_notice_ids)
                     and kind = 'late_adjustment'
                     and source_id is not null);
  update money_move_notices
     set dismissed_at = now(), dismissed_by = auth.uid()
   where id = any (p_notice_ids)
     and dismissed_at is null;
end;
$$;
revoke execute on function public.dismiss_money_move_notices(uuid[]) from public;
grant execute on function public.dismiss_money_move_notices(uuid[]) to authenticated;
