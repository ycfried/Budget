-- Owner, Dec 16, 2026: refund of a charity/expense purchase must link
-- ($67.56 Amazon refund, exact purchase kind=charity). Widen purchase
-- kinds in the 3-arg link_refund the app calls. Applied live Dec 16.
CREATE OR REPLACE FUNCTION public.link_refund(p_refund_id uuid, p_purchase_id uuid, p_confirm_closed_week boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ref transactions%rowtype;
  v_pur transactions%rowtype;
  v_linked_total integer;
  v_now date;
  v_cur_week date;
  v_ref_week date;
  v_pur_week date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_ref from transactions where id = p_refund_id;
  if not found then raise exception 'refund not found'; end if;
  select * into v_pur from transactions where id = p_purchase_id;
  if not found then raise exception 'purchase not found'; end if;
  if v_ref.household_id <> v_pur.household_id then raise exception 'refund and purchase are in different households'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_ref.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_ref.kind <> 'refund' then raise exception 'not a refund'; end if;
  if v_pur.kind not in ('charge', 'fund_charge', 'charity', 'expense') then raise exception 'not a purchase'; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then raise exception 'refund is excluded or reversed'; end if;
  if v_pur.excluded is true or v_pur.state in ('excluded', 'reversed') then raise exception 'purchase is excluded or reversed'; end if;
  if v_ref.original_purchase_id is not null then
    if v_ref.original_purchase_id = p_purchase_id then return p_purchase_id; end if;
    raise exception 'refund is already linked — unlink it first';
  end if;
  -- Refund destination decision (Dec 9, 2026, Q8): a refund
  -- decided to a fund other than Spending has already had its
  -- money moved there — linking it now would count the money
  -- twice. A Spending decision keeps the refund linkable.
  if exists (select 1 from refund_destination_decisions
             where refund_id = p_refund_id and destination <> 'spending') then
    raise exception 'this refund was decided to go to a fund — it cannot be linked';
  end if;
  -- P2-N8: the suffixes must match exactly, and a NULL suffix on
  -- either side is a mismatch, not a match. The old `<>` test
  -- passed on NULL (NULL <> anything is NULL, not true), so a
  -- refund with an unknown card could be linked to any purchase.
  if v_ref.card_suffix is null or v_pur.card_suffix is null
     or v_ref.card_suffix <> v_pur.card_suffix then
    raise exception 'refund and purchase are on different cards';
  end if;
  if v_pur.date > v_ref.date then raise exception 'purchase is after the refund'; end if;
  -- P2-N9 (same class as the auto-link lock): lock the purchase row
  -- before reading the linked total it gates, so two concurrent
  -- manual links to the same purchase cannot both pass the fit
  -- check. P2-N6: the total counts only live linked refunds —
  -- trashed/reversed ones no longer consume the purchase's room.
  perform 1 from transactions where id = p_purchase_id for update;
  select coalesce(sum(abs(amount_cents)), 0) into v_linked_total from transactions
    where original_purchase_id = p_purchase_id
      and kind = 'refund'
      and excluded is not true and state not in ('excluded', 'reversed');
  if abs(v_ref.amount_cents) + v_linked_total > v_pur.amount_cents then
    raise exception 'refund is more than the purchase has left to refund';
  end if;
  -- Closed-Week Guard (Dec 3, 2026, v1): linking moves the refund
  -- from netting against its own week's charges to restoring the
  -- purchase's week, so BOTH weeks' math can move. Guard on either
  -- week being closed (earliest closed week reported); needs the
  -- caller's explicit confirmation (see closed-week-guard.sql).
  -- Placed after the fit checks, so a link that cannot happen anyway
  -- still reports its own reason.
  v_ref_week := v_ref.date - extract(dow from v_ref.date)::int;
  v_pur_week := v_pur.date - extract(dow from v_pur.date)::int;
  -- N-F3 (Dec 3, 2026): locked weeks are REFUSED, not
  -- confirm-first — a locked week's math is frozen. Checked BEFORE
  -- the closed-week guard so a locked week can never be confirmed
  -- through. Both weeks matter: linking moves the refund between
  -- the refund's week and the purchase's week.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  if v_cur_week > v_ref_week + 35 or v_cur_week > v_pur_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  perform public.guard_closed_weeks(v_ref.household_id, v_ref_week, v_pur_week, p_confirm_closed_week);
  update transactions set original_purchase_id = p_purchase_id where id = p_refund_id;
  return p_purchase_id;
end;
$function$
;
