-- Extra Spending tag guard (owner, Dec 1, 2026, 11:22 PM).
--
-- A purchase can only be tagged to the Extra Spending fund when
-- the remaining cap (ledger sum minus tagged charges net of their
-- linked refunds; pending top-ups do NOT count) covers its full
-- amount. Otherwise the tag is refused and nothing is tagged.
-- This supersedes the earlier Q5 yes (tagging beyond the cap
-- allowed). Same refuse-if-exceeds pattern as Take Money Out.
-- Chanuka and other event funds do NOT check the cap — this guard
-- is Extra Spending (kind='savings') only.
--
-- Repo home note: set_transaction_event_fund previously had NO
-- repo file (it was created outside the repo; the spec's
-- supabase/event-funds.sql does not exist). This file is now its
-- home: the full function below is the live definition plus the
-- guard. Do not re-apply any other copy of this function.
--
-- Applied live Dec 2, 2026. Verify after: tagging a charge above
-- the remaining cap raises 'Not enough in ...'; tagging within
-- the cap still works; Chanuka tagging is unaffected.

create or replace function public.set_transaction_event_fund(p_transaction_id uuid, p_fund_id uuid default null::uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_txn transactions%rowtype;
  v_fund event_funds%rowtype;
  v_cap integer;
  v_spent integer;
  v_refunds integer;
  v_remaining integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_txn from transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_txn.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if p_fund_id is not null then
    if v_txn.kind <> 'charge' then raise exception 'only a purchase can go on an event fund'; end if;
    if v_txn.excluded = true or v_txn.state = 'reversed' then
      raise exception 'a trashed or reversed row cannot go on an event fund';
    end if;
    select * into v_fund from event_funds where id = p_fund_id;
    if not found then raise exception 'event fund not found'; end if;
    if v_fund.household_id <> v_txn.household_id then
      raise exception 'the fund and the purchase are in different households';
    end if;
    if v_fund.status <> 'active' or (v_fund.ends_on is not null and v_fund.ends_on < current_date) then
      raise exception 'that event fund has ended';
    end if;
    -- Extra Spending tag guard (owner, Dec 1, 2026): only the
    -- permanent ledger-backed fund checks the cap. Lock the fund
    -- row so two concurrent tags cannot both pass on the same
    -- remaining cap.
    if v_fund.kind = 'savings' then
      select * into v_fund from event_funds where id = p_fund_id for update;
      -- Cap = the fund ledger sum. Pending top-ups are not in the
      -- ledger (they live in fund_topups until confirmed), so they
      -- do not count — as specified.
      select coalesce(sum(amount_cents), 0) into v_cap
        from fund_ledger where household_id = v_txn.household_id;
      -- Spent = tagged charges net of their linked refunds,
      -- mirroring EventFund.spentCents in the app (charges minus
      -- linked refunds, floored at 0). The row being tagged is
      -- excluded: if it is already on this fund it already counts,
      -- and a re-tag must not double-count it.
      select coalesce(sum(amount_cents), 0) into v_spent
        from transactions
       where event_fund_id = p_fund_id
         and kind = 'charge'
         and coalesce(excluded, false) = false
         and state <> 'excluded'
         and state <> 'reversed'
         and id <> p_transaction_id;
      select coalesce(sum(abs(amount_cents)), 0) into v_refunds
        from transactions r
       where r.kind = 'refund'
         and coalesce(r.excluded, false) = false
         and r.state <> 'excluded'
         and r.state <> 'reversed'
         and r.original_purchase_id in (
           select id from transactions
            where event_fund_id = p_fund_id
              and kind = 'charge'
              and coalesce(excluded, false) = false
              and state <> 'excluded'
              and state <> 'reversed'
              and id <> p_transaction_id
         );
      v_spent := greatest(0, v_spent - v_refunds);
      v_remaining := v_cap - v_spent;
      if v_txn.amount_cents > v_remaining then
        raise exception 'Not enough in % — % left', v_fund.name,
          '$' || trim(to_char(v_remaining / 100.0, 'FM999999990.00'));
      end if;
    end if;
  end if;
  update transactions set event_fund_id = p_fund_id where id = p_transaction_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_txn.household_id, auth.uid(), 'admin',
            case when p_fund_id is null then 'Purchase moved to regular spending' else 'Purchase moved to event fund' end,
            v_txn.merchant || ' ' || v_txn.amount_cents::text || ' cents'
            || case when p_fund_id is null then ' moved back to regular spending.'
                    else ' moved to event fund "' || v_fund.name || '".' end);
end;
$function$;
