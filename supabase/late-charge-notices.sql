-- Late-charge notices (Dec 6, 2026) — a late charge that lands in a
-- closed week and moves the numbers must not arrive silently.
-- When week-close recomputes a closed (not locked) week and the
-- week's totals change because a transaction arrived after the week
-- first closed, it records a notice here. The app shows the newest
-- undismissed notice as a banner on Home (what arrived, which week,
-- how the past overspend and this week's allowance changed) with a
-- link to the transaction, so the owner can see it and exclude it
-- if it is a mistake. The accounting is unchanged — this is
-- visibility only; the debt math and the debt rule are untouched.
--
-- WHAT THIS FILE DOES:
--   * late_charge_notices: one row per (week, totals-change) event.
--     A recompute that does not change the totals creates nothing
--     (idempotent by construction), and the partial unique index
--     makes a repeat detection of the same resulting state a
--     no-op. Several late transactions arriving together in one
--     run share one notice (one per week per change, not one per
--     transaction).
--   * dismiss_late_charge_notice RPC (any household member, SECURITY
--     DEFINER): marks a notice dismissed. Dismissal hides the
--     banner; it does not change any numbers and it is not an
--     audit-logged money action.
--
-- Apply via the Supabase SQL editor. Additive only; re-running is
-- safe (IF NOT EXISTS guards; the RPC is CREATE OR REPLACE).

create table if not exists late_charge_notices (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  week_start date not null,
  old_outgoing_debt_cents int not null,
  new_outgoing_debt_cents int not null,
  old_surplus_cents int not null,
  new_surplus_cents int not null,
  debt_payment_before_cents int not null,
  debt_payment_after_cents int not null,
  late_charges jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  dismissed_at timestamptz
);
create index if not exists late_charge_notices_household_idx
  on late_charge_notices (household_id, created_at desc);
-- One undismissed notice per (week, resulting totals): a repeat
-- detection of the same change is a no-op (the Edge Function
-- ignores the 23505). A later change to different totals is a new
-- notice, and a dismissed notice does not block a new one.
create unique index if not exists late_charge_notices_undismissed_unique
  on late_charge_notices (household_id, week_start, new_outgoing_debt_cents, new_surplus_cents)
  where dismissed_at is null;

alter table late_charge_notices enable row level security;
drop policy if exists "members read own late charge notices" on late_charge_notices;
create policy "members read own late charge notices"
  on late_charge_notices for select
  using (household_id in (select household_id from household_members where user_id = auth.uid()));
grant select on late_charge_notices to authenticated;

create or replace function public.dismiss_late_charge_notice(p_notice_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_household uuid;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select household_id into v_household from late_charge_notices where id = p_notice_id;
  if not found then raise exception 'notice not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_household and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;
  update late_charge_notices set dismissed_at = now()
    where id = p_notice_id and dismissed_at is null;
end;
$$;
revoke execute on function public.dismiss_late_charge_notice(uuid) from public;
grant execute on function public.dismiss_late_charge_notice(uuid) to authenticated;
