-- Separate clears the pattern + cleanup false pending identical
-- pairs (owner, Dec 18, 2026). Avraham $1,000 weekly Zelle flagged
-- Nov29/Dec4/Dec14 vs Dec18 via canonical Pass 3's old 30-day
-- window. Cleanup: pending identical-charge pairs >2 days apart,
-- or with a prior Separate for the pattern, resolve separate.
CREATE OR REPLACE FUNCTION public.resolve_duplicate_candidate(p_candidate_id uuid, p_action text, p_note text, p_remember_alias boolean DEFAULT false, p_confirm_closed_week boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cand duplicate_candidates%rowtype;
  v_dup transactions%rowtype;
  v_canon transactions%rowtype;
  v_note text;
  v_na text;
  v_nb text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_cand from duplicate_candidates where id = p_candidate_id for update;
  if not found then raise exception 'duplicate candidate not found'; end if;
  if v_cand.status <> 'pending' then raise exception 'duplicate candidate is not pending'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_cand.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select * into v_dup from transactions where id = v_cand.duplicate_transaction_id;
  if not found then raise exception 'duplicate transaction not found'; end if;
  select * into v_canon from transactions where id = v_cand.canonical_transaction_id;
  if not found then raise exception 'canonical transaction not found'; end if;
  if v_dup.household_id <> v_cand.household_id or v_canon.household_id <> v_cand.household_id then
    raise exception 'candidate transactions belong to another household';
  end if;
  v_note := nullif(btrim(coalesce(p_note, '')), '');
  if p_action = 'merge' then
    -- Closed-Week Guard (Dec 3, 2026, v1): merging excludes the
    -- duplicate row (removing it from its week's math) and can carry
    -- user-applied state onto the kept row, so EITHER row's week can
    -- move. Guard on either week being closed (earliest closed week
    -- reported); needs the caller's explicit confirmation
    -- (see closed-week-guard.sql). Before the first write, so a
    -- refused merge changes nothing.
    perform public.guard_closed_weeks(v_cand.household_id,
      v_dup.date - extract(dow from v_dup.date)::int,
      v_canon.date - extract(dow from v_canon.date)::int,
      p_confirm_closed_week);
    update transactions set excluded = true, state = 'excluded',
      pre_exclusion_state = case
        when v_dup.state <> 'excluded' then v_dup.state
        else v_dup.pre_exclusion_state
      end
      where id = v_cand.duplicate_transaction_id;
    -- Merge-carry (owner, Dec 1, 2026): user-applied state on the
    -- duplicate row survives on the kept canonical row — same helper
    -- as the auto-merge (fund tag, fund cover, P2P marker, logo,
    -- refund link, splits, pending requests/review items).
    perform public.carry_merge_state(v_cand.canonical_transaction_id, v_cand.duplicate_transaction_id);
    -- I-F4(a) (Dec 3, 2026): same flip as the auto-merge above — a
    -- merge proves the kept purchase is real, so a provisional kept
    -- row becomes verified instead of staying provisional forever.
    update transactions set state = 'verified'
     where id = v_cand.canonical_transaction_id and state = 'provisional';
    -- Refund-link guard (Nov 20, 2026 — Walmart case): a refund
    -- may link to the duplicate row. Move live linked refunds to
    -- the kept canonical row so the refund restores the purchase
    -- that is actually counted.
    -- Build 68 (Nov 23, 2026 — Toiremorg charity case): only
    -- re-point when the kept row is a LIVE PURCHASE (charge /
    -- fund_charge). A charity (or other non-purchase) kept row
    -- cannot receive linked refunds — repoint_refund_links raises
    -- 'repoint target is not a live purchase' and aborts the whole
    -- merge. For a non-purchase kept row, unlink any refunds on the
    -- duplicate instead so they can re-link or fall to the unlinked
    -- fallback, and let the merge proceed.
    if exists (select 1 from transactions
                where id = v_cand.canonical_transaction_id
                  and kind in ('charge', 'fund_charge')
                  and excluded is not true
                  and state not in ('excluded', 'reversed')) then
      perform public.repoint_refund_links(v_cand.duplicate_transaction_id, v_cand.canonical_transaction_id);
    else
      perform public.repoint_refund_links(v_cand.duplicate_transaction_id, null);
    end if;

    if v_note is null then v_note := 'merge'; end if;
    update duplicate_candidates
      set status = 'merged', resolved_at = now(), resolved_by = auth.uid(), resolution_note = v_note
      where id = p_candidate_id;
    insert into audit_log (household_id, actor, actor_name, action, detail)
      values (v_cand.household_id, auth.uid(), 'admin', 'Duplicate merged',
              'Merged duplicate ' || v_cand.duplicate_transaction_id::text
              || ' (' || coalesce(v_dup.merchant, '') || ' ' || coalesce(v_dup.amount_cents, 0)::text
              || ' cents) into canonical ' || v_cand.canonical_transaction_id::text
              || ' (' || coalesce(v_canon.merchant, '') || ' ' || coalesce(v_canon.amount_cents, 0)::text
              || ' cents). Duplicate excluded, not deleted. Note: ' || v_note);
    if p_remember_alias then
      v_na := upper(regexp_replace(btrim(v_cand.merchant_a), '\s+', ' ', 'g'));
      v_nb := upper(regexp_replace(btrim(v_cand.merchant_b), '\s+', ' ', 'g'));
      if v_na > v_nb then
        insert into merchant_aliases (household_id, name_a, name_b, confirmed_by)
          values (v_cand.household_id, v_nb, v_na, auth.uid())
          on conflict (household_id, name_a, name_b) do nothing;
      else
        insert into merchant_aliases (household_id, name_a, name_b, confirmed_by)
          values (v_cand.household_id, v_na, v_nb, auth.uid())
          on conflict (household_id, name_a, name_b) do nothing;
      end if;
    end if;
    return;
  end if;
  if p_action = 'separate' then
    if v_note is null then v_note := 'separate'; end if;
    update duplicate_candidates
      set status = 'separate', resolved_at = now(), resolved_by = auth.uid(), resolution_note = v_note
      where id = p_candidate_id;
    -- One Separate clears the whole pattern (owner, Dec 18, 2026):
    -- every other pending pair with the same merchant + amount +
    -- compatible card is the same recurring charge, so it resolves
    -- separate too instead of making the owner tap through each.
    update duplicate_candidates c
      set status = 'separate', resolved_at = now(), resolved_by = auth.uid(),
          resolution_note = 'separate (pattern)'
      from transactions ta, transactions tb
     where c.household_id = v_cand.household_id
       and c.status = 'pending'
       and c.id <> p_candidate_id
       and ta.id = c.canonical_transaction_id
       and tb.id = c.duplicate_transaction_id
       and ta.amount_cents = v_canon.amount_cents
       and tb.amount_cents = v_canon.amount_cents
       and public.merchant_rule_squash(ta.merchant) = public.merchant_rule_squash(v_canon.merchant)
       and public.merchant_rule_squash(tb.merchant) = public.merchant_rule_squash(v_canon.merchant)
       and (coalesce(ta.card_suffix,'0000') = coalesce(v_canon.card_suffix,'0000')
            or coalesce(ta.card_suffix,'0000') = '0000' or coalesce(v_canon.card_suffix,'0000') = '0000')
       and (coalesce(tb.card_suffix,'0000') = coalesce(v_canon.card_suffix,'0000')
            or coalesce(tb.card_suffix,'0000') = '0000' or coalesce(v_canon.card_suffix,'0000') = '0000');
    insert into audit_log (household_id, actor, actor_name, action, detail)
      values (v_cand.household_id, auth.uid(), 'admin', 'Duplicate kept separate',
              'Kept ' || v_cand.canonical_transaction_id::text || ' and '
              || v_cand.duplicate_transaction_id::text
              || ' as separate purchases. Note: ' || v_note);
    return;
  end if;
  raise exception 'unknown action: % (expected merge or separate)', p_action;
end;
$function$;

update duplicate_candidates c
  set status = 'separate', resolved_at = now(),
      resolution_note = 'separate (recurring cleanup Dec 18)'
  from transactions ta, transactions tb
 where c.status = 'pending'
   and c.reason = 'identical-charge'
   and ta.id = c.canonical_transaction_id
   and tb.id = c.duplicate_transaction_id
   and (abs(ta.date - tb.date) > 2
        or (ta.date <> tb.date and public.separate_learned_count(
              c.household_id, ta.merchant, ta.amount_cents, ta.card_suffix) >= 1)
        or (ta.date = tb.date and public.separate_learned_count(
              c.household_id, ta.merchant, ta.amount_cents, ta.card_suffix) >= 3));
