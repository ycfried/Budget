-- Weekly set-aside for Extra Spending (owner, Dec 1, 2026, 11:22 PM).
--
-- A fixed weekly amount, set in the Weekly Allowance Calculator,
-- deducted from the suggested allowance, credited to the fund when
-- the new week opens (week-close inserts a fund_ledger row, kind
-- 'set_aside'). The amount lives on the household so week-close
-- (server-side) can read it; the calculator writes through to it
-- on save and keeps a device-local copy for instant display.
-- Defaults to $0 (no set-aside). The week's surplus is computed
-- net of the set-aside, so the same dollar is never credited
-- twice (see supabase/functions/week-close/index.ts).
--
-- Applied live Dec 2, 2026. Verify after: the column exists with
-- default 0 on every household; the RPC sets and audits it.
--
-- N-F9 (Dec 3, 2026): the 2-arg RPC in this file is STALE — the live
-- form is the 3-arg (p_household_id, p_cents, p_mode) from
-- set-aside-redesign.sql (Model B, Dec 3). This file now carries the
-- live 3-arg body so re-applying it cannot add a second overload.
-- The kind CHECK below is likewise the live 8-kind list.

alter table public.households
  add column if not exists weekly_set_aside_cents integer not null default 0;

-- The week-close set-aside credit inserts fund_ledger kind
-- 'set_aside'. The live kind CHECK (fund_ledger_kind_check) does
-- not allow it yet — add it (keeping the live list, which already
-- has 'restoration' that the repo's fund-ledger.sql lacks).
alter table public.fund_ledger
  drop constraint if exists fund_ledger_kind_check;
alter table public.fund_ledger
  add constraint fund_ledger_kind_check
  check (kind in ('release', 'allocation', 'override_allocation', 'adjustment', 'reversal', 'restoration', 'set_aside', 'allowance_transfer')); -- N-F9 (Dec 3, 2026): live allows 8 kinds

-- Mirror set_base_allowance (supabase/04-admin-rpcs.sql §6):
-- auth, non-negative, admin-only, row lock, audit, grants.
CREATE OR REPLACE FUNCTION public.set_weekly_set_aside(p_household_id uuid, p_cents integer DEFAULT NULL::integer, p_mode text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_old_cents integer;
  v_old_mode text;
  v_new_cents integer;
  v_new_mode text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_cents is null and p_mode is null then raise exception 'nothing to change'; end if;
  if p_cents is not null and p_cents < 0 then raise exception 'set-aside must be non-negative'; end if;
  if p_mode is not null and p_mode not in ('on', 'off') then raise exception 'set-aside mode must be on or off'; end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select weekly_set_aside_cents, weekly_set_aside_mode into v_old_cents, v_old_mode
    from households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_new_cents := coalesce(p_cents, v_old_cents);
  v_new_mode := coalesce(p_mode, v_old_mode);
  update households
    set weekly_set_aside_cents = v_new_cents, weekly_set_aside_mode = v_new_mode
    where id = p_household_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Weekly set-aside changed',
            'Weekly set-aside changed from ' || v_old_cents::text || ' cents (' || coalesce(v_old_mode, 'on') || ') to ' || v_new_cents::text || ' cents (' || v_new_mode || ').');
end;
$function$;
revoke execute on function public.set_weekly_set_aside(uuid, integer, text) from public;
grant execute on function public.set_weekly_set_aside(uuid, integer, text) to authenticated;
