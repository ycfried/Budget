-- Per-fund hide/show on Home for event funds (build 140, owner
-- Dec 2, 2026).
--
-- The fixed cards (Extra Spending "fund", Overspent "debt") already
-- hide via `households.fund_hidden`; event funds (Chanuka) had no
-- toggle. Storage decision: the SAME map, keyed "event:<fund-uuid>"
-- — one map, one RPC, no new column, and the hide state travels
-- with the household row the app already reads. Default VISIBLE
-- (a missing key means shown, per the Nov 29 auto-show rule).
--
-- This patch only widens the key check of the live function: it
-- now also accepts "event:<uuid>" where the uuid is a real
-- event_fund in this household (junk keys are still refused, so
-- the map cannot fill with typos). Everything else — admin-only,
-- jsonb_set / `-` removal, audit entries — is unchanged, except
-- the audit detail now names the fund ("Chanuka") instead of the
-- raw key for event funds.
--
-- Apply: psql / Supabase SQL editor, once. Idempotent
-- (create or replace). The app half (build 140) calls the same
-- RPC with the "event:<uuid>" key; until this lands, that call
-- raises 'only Savings and Overspent can be hidden from Home'
-- and the app shows a red toast.
--
-- Live-case check after applying (live household, Chanuka fund
-- dfa3455f-3409-432c-b3de-bfdfab3edf8f):
--   select public.set_fund_hidden(
--     '647d1f23-606f-43af-92e5-1de2f1f34377',
--     'event:dfa3455f-3409-432c-b3de-bfdfab3edf8f', true);
-- must return the map with the event key set, and a second call
-- with false must remove it again.

create or replace function public.set_fund_hidden(
  p_household_id uuid, p_fund_key text, p_hidden boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_hidden_map jsonb;
  v_event_fund_id uuid;
  v_label text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  -- Fixed keys as before; event keys are "event:<fund-uuid>" and
  -- must name a real event fund in this household.
  if p_fund_key is null then
    raise exception 'only Savings and Overspent can be hidden from Home';
  elsif p_fund_key like 'event:%' then
    begin
      v_event_fund_id := (substring(p_fund_key from 7))::uuid;
    exception when others then
      raise exception 'invalid event fund key';
    end;
    select name into v_label
      from public.event_funds
     where id = v_event_fund_id
       and household_id = p_household_id;
    if v_label is null then
      raise exception 'event fund not found in this household';
    end if;
  elsif p_fund_key not in ('fund', 'debt') then
    raise exception 'only Savings and Overspent can be hidden from Home';
  else
    v_label := p_fund_key;
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if p_hidden then
    update public.households
       set fund_hidden = jsonb_set(fund_hidden, array[p_fund_key], to_jsonb(true), true)
     where id = p_household_id
     returning fund_hidden into v_hidden_map;
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Fund hidden from Home',
            'Fund ' || v_label || ' hidden from Home.');
  else
    update public.households
       set fund_hidden = fund_hidden - p_fund_key
     where id = p_household_id
     returning fund_hidden into v_hidden_map;
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Fund shown on Home',
            'Fund ' || v_label || ' shown on Home again.');
  end if;
  if v_hidden_map is null then raise exception 'household not found'; end if;
  return v_hidden_map;
end;
$function$;
