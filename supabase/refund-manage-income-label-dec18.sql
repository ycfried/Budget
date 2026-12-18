-- Dec 18, 2026 (owner):
-- 1. Reclassify reason is optional for every kind, income included.
--    For income the optional field is the income source label
--    (e.g. Cheder): stored as the row's merchant/display name and
--    as the charity accrual's source_label. Blank keeps bank name.
-- 2. Manage Refund: change or clear a refund's destination,
--    reversing the prior destination's money first.

create or replace function public.reclassify_transaction(txn_id uuid, new_kind text, reason text, p_confirm_closed_week boolean default false)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_row transactions%rowtype;
  v_now date;
  v_cur_week date;
  v_tx_week date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if new_kind is null or new_kind not in ('charge', 'refund', 'fund_charge', 'payment', 'cashback', 'transfer', 'income', 'charity') then
    raise exception 'invalid kind: must be charge, refund, fund_charge, payment, cashback, transfer, income, or charity';
  end if;
  select * into v_row from transactions where id = txn_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_row.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  v_tx_week := v_row.date - extract(dow from v_row.date)::int;
  if (v_cur_week > v_tx_week + 35) and not coalesce(p_confirm_closed_week, false) then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  perform public.guard_closed_week(v_row.household_id, v_tx_week, p_confirm_closed_week);
  update transactions set kind = new_kind where id = txn_id;
  -- Income source label (optional): display name + accrual label.
  if new_kind = 'income' and reason is not null and btrim(reason) <> '' then
    update transactions set merchant = btrim(reason) where id = txn_id;
    update charity_income set source_label = btrim(reason)
     where household_id = v_row.household_id and transaction_id = txn_id and status = 'active';
  end if;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_row.household_id, auth.uid(), 'admin', 'Transaction reclassified',
            v_row.merchant || ' ' || v_row.amount_cents::text || ' cents reclassified from '
            || v_row.kind || ' to ' || new_kind
            || case when reason is not null and btrim(reason) <> ''
                    then ' — reason: ' || reason else ' — no reason given' end || '.');
  begin
    if new_kind = 'refund' then
      perform public.auto_link_refund(txn_id);
    elsif new_kind in ('charge', 'fund_charge') then
      perform public.link_refunds_to_purchase(txn_id);
    end if;
  exception when others then
    null;
  end;
end;
$function$;

create or replace function public.change_refund_destination(
  p_refund_id uuid,
  p_destination text default null,
  p_fund_id uuid default null,
  p_confirm_closed_week boolean default false)
 returns text
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_ref transactions%rowtype;
  v_old refund_destination_decisions%rowtype;
  v_has_old boolean := false;
  v_ref_week date;
  v_now date;
  v_cur_week date;
  v_amount integer;
  v_fund event_funds%rowtype;
  v_debt integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_destination is not null
     and p_destination not in ('spending', 'tzedaka', 'extra_spending', 'event_fund', 'debt') then
    raise exception 'invalid destination: %', p_destination;
  end if;
  select * into v_ref from transactions where id = p_refund_id;
  if not found then raise exception 'refund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_ref.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_ref.kind <> 'refund' then raise exception 'not a refund'; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then
    raise exception 'refund is excluded or reversed';
  end if;
  if v_ref.original_purchase_id is not null then
    raise exception 'refund is linked — unlink it first';
  end if;
  select * into v_old from refund_destination_decisions where refund_id = p_refund_id;
  v_has_old := found;
  if p_destination = 'event_fund' then
    if p_fund_id is null then raise exception 'an event fund destination needs a fund'; end if;
    select * into v_fund from event_funds where id = p_fund_id;
    if not found or v_fund.household_id <> v_ref.household_id then
      raise exception 'fund not found';
    end if;
  elsif p_fund_id is not null then
    raise exception 'a fund is only used with the event_fund destination';
  end if;

  v_amount := abs(v_ref.amount_cents);
  v_ref_week := v_ref.date - extract(dow from v_ref.date)::int;
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  if (v_cur_week > v_ref_week + 35) and not coalesce(p_confirm_closed_week, false) then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  perform public.guard_closed_week(v_ref.household_id, v_ref_week, p_confirm_closed_week);

  -- Reverse the prior destination's money.
  if v_has_old then
    if v_old.destination = 'extra_spending' then
      insert into fund_ledger (household_id, kind, amount_cents, week_start, note, created_by)
        values (v_ref.household_id, 'refund', -v_amount, v_ref_week,
                'Refund ' || coalesce(v_ref.merchant, '') || ' destination changed — taken back from Extra Spending.',
                auth.uid());
    elsif v_old.destination = 'event_fund' and v_old.fund_id is not null then
      update event_funds set amount_cents = amount_cents - v_amount where id = v_old.fund_id;
    elsif v_old.destination = 'debt' then
      delete from debt_payments
       where id = (select id from debt_payments
                    where household_id = v_ref.household_id and source = 'refund'
                      and amount_cents = v_amount and week_start = v_ref_week
                    order by created_at desc limit 1);
    end if;
    delete from refund_destination_decisions where id = v_old.id;
  end if;

  if p_destination is null then
    insert into audit_log (household_id, actor, actor_name, action, detail)
      values (v_ref.household_id, auth.uid(), 'admin', 'Refund destination cleared',
              'Refund ' || coalesce(v_ref.merchant, '') || ' ' || v_ref.amount_cents::text
              || ' cents destination cleared; it needs a decision again.');
    return 'none';
  end if;

  -- Apply the new destination's money (same effects as decide).
  if p_destination = 'extra_spending' then
    insert into fund_ledger (household_id, kind, amount_cents, week_start, note, created_by)
      values (v_ref.household_id, 'refund', v_amount, v_ref_week,
              'Refund ' || coalesce(v_ref.merchant, '') || ' ' || v_ref.amount_cents::text || ' cents to Extra Spending.',
              auth.uid());
  elsif p_destination = 'event_fund' then
    update event_funds set amount_cents = amount_cents + v_amount where id = p_fund_id;
  elsif p_destination = 'debt' then
    v_debt := public.debt_balance_cents(v_ref.household_id);
    if v_debt <= 0 then raise exception 'there is no debt to pay'; end if;
    if v_amount > v_debt then
      raise exception 'refund is more than the debt left: % cents', v_debt;
    end if;
    insert into debt_payments (household_id, amount_cents, source, week_start, note, created_by)
      values (v_ref.household_id, v_amount, 'refund', v_ref_week,
              'Refund ' || coalesce(v_ref.merchant, '') || ' to debt.', auth.uid());
  end if;

  insert into refund_destination_decisions (household_id, refund_id, destination, fund_id, decided_by)
    values (v_ref.household_id, p_refund_id, p_destination, p_fund_id, auth.uid());
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_ref.household_id, auth.uid(), 'admin', 'Refund destination changed',
            'Refund ' || coalesce(v_ref.merchant, '') || ' ' || v_ref.amount_cents::text
            || ' cents now goes to ' || p_destination || '.');
  return p_destination;
end;
$function$;

revoke all on function public.change_refund_destination(uuid, text, uuid, boolean) from public;
grant execute on function public.change_refund_destination(uuid, text, uuid, boolean) to authenticated;
