-- Dec 18, 2026 (owner imperative): settled/dismissed Review items
-- never reappear. A Separate decision teaches the identical-charge
-- check: same merchant + amount + card on a different day is a
-- recurring charge, never flagged again. Same-day identical pairs
-- still flag unless an established cadence exists (>=3 prior
-- Separate decisions for that merchant+amount+card).

create or replace function public.separate_learned_count(
  p_household_id uuid, p_merchant text, p_amount_cents integer, p_card_suffix text)
 returns integer
 language sql
 stable
 security definer
 set search_path to 'public'
as $function$
  select count(*)::integer
    from public.duplicate_candidates c
    join public.transactions ta on ta.id = c.canonical_transaction_id
    join public.transactions tb on tb.id = c.duplicate_transaction_id
   where c.household_id = p_household_id
     and c.status = 'separate'
     and ta.amount_cents = p_amount_cents
     and tb.amount_cents = p_amount_cents
     and public.merchant_rule_squash(ta.merchant) = public.merchant_rule_squash(p_merchant)
     and public.merchant_rule_squash(tb.merchant) = public.merchant_rule_squash(p_merchant)
     and (coalesce(ta.card_suffix, '0000') = coalesce(p_card_suffix, '0000')
          or coalesce(ta.card_suffix, '0000') = '0000'
          or coalesce(p_card_suffix, '0000') = '0000')
     and (coalesce(tb.card_suffix, '0000') = coalesce(p_card_suffix, '0000')
          or coalesce(tb.card_suffix, '0000') = '0000'
          or coalesce(p_card_suffix, '0000') = '0000');
$function$;

revoke all on function public.separate_learned_count(uuid, text, integer, text) from public;
grant execute on function public.separate_learned_count(uuid, text, integer, text) to authenticated, service_role;

create or replace function public.backstop_identical_charge_duplicates(p_household_id uuid)
 returns table(pairs_flagged integer)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_pair record;
  v_canonical_id uuid;
  v_duplicate_id uuid;
  v_canonical_merchant text;
  v_duplicate_merchant text;
  v_flagged integer := 0;
begin
  for v_pair in
    select t1.id as a_id, t1.merchant as a_merchant, t1.source as a_source, t1.created_at as a_created,
           t2.id as b_id, t2.merchant as b_merchant, t2.source as b_source, t2.created_at as b_created
      from public.transactions t1
      join public.transactions t2
        on t2.household_id = t1.household_id
       and t2.amount_cents = t1.amount_cents
       and t2.id > t1.id
       and abs(t2.date - t1.date) <= 2
     where t1.household_id = p_household_id
       and t1.date >= '2026-11-01'
       and t2.date >= '2026-11-01'
       and t1.excluded = false and t1.state not in ('excluded', 'reversed')
       and t2.excluded = false and t2.state not in ('excluded', 'reversed')
       and public.merchant_rule_squash(t1.merchant) = public.merchant_rule_squash(t2.merchant)
       and (coalesce(t1.card_suffix, '0000') = coalesce(t2.card_suffix, '0000')
            or coalesce(t1.card_suffix, '0000') = '0000'
            or coalesce(t2.card_suffix, '0000') = '0000')
       and position('TOIREMORG' in public.merchant_rule_squash(t1.merchant)) = 0
       and position('TOIREMORG' in public.merchant_rule_squash(t2.merchant)) = 0
       and not exists (select 1 from public.duplicate_candidates c
                        where c.household_id = p_household_id
                          and ((c.canonical_transaction_id = t1.id and c.duplicate_transaction_id = t2.id)
                               or (c.canonical_transaction_id = t2.id and c.duplicate_transaction_id = t1.id)))
       -- Learned Separate (Dec 18, 2026): different-day identical
       -- with any prior Separate = recurring, never flag. Same-day
       -- needs an established cadence (>=3 prior Separate).
       and not (
         (abs(t2.date - t1.date) >= 1
          and public.separate_learned_count(p_household_id, t1.merchant, t1.amount_cents, t1.card_suffix) >= 1)
         or
         (t2.date = t1.date
          and public.separate_learned_count(p_household_id, t1.merchant, t1.amount_cents, t1.card_suffix) >= 3)
       )
  loop
    if v_pair.a_source = 'plaid' and v_pair.b_source <> 'plaid' then
      v_canonical_id := v_pair.a_id; v_duplicate_id := v_pair.b_id;
      v_canonical_merchant := v_pair.a_merchant; v_duplicate_merchant := v_pair.b_merchant;
    elsif v_pair.b_source = 'plaid' and v_pair.a_source <> 'plaid' then
      v_canonical_id := v_pair.b_id; v_duplicate_id := v_pair.a_id;
      v_canonical_merchant := v_pair.b_merchant; v_duplicate_merchant := v_pair.a_merchant;
    elsif v_pair.a_created <= v_pair.b_created then
      v_canonical_id := v_pair.a_id; v_duplicate_id := v_pair.b_id;
      v_canonical_merchant := v_pair.a_merchant; v_duplicate_merchant := v_pair.b_merchant;
    else
      v_canonical_id := v_pair.b_id; v_duplicate_id := v_pair.a_id;
      v_canonical_merchant := v_pair.b_merchant; v_duplicate_merchant := v_pair.a_merchant;
    end if;
    insert into public.duplicate_candidates
      (household_id, canonical_transaction_id, duplicate_transaction_id,
       reason, merchant_a, merchant_b)
    values
      (p_household_id, v_canonical_id, v_duplicate_id,
       'identical-charge',
       upper(regexp_replace(btrim(v_canonical_merchant), '\s+', ' ', 'g')),
       upper(regexp_replace(btrim(v_duplicate_merchant), '\s+', ' ', 'g')))
    on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
    if found then
      v_flagged := v_flagged + 1;
    end if;
  end loop;
  return query select v_flagged;
end;
$function$;

-- Clean up pending identical-charge candidates the learned rule
-- now covers (all households).
update public.duplicate_candidates c
   set status = 'separate',
       resolution_note = 'Recurring charge — Separate already taught this merchant, amount and card (Dec 18, 2026)',
       resolved_at = now()
  from public.transactions ta, public.transactions tb
 where c.status = 'pending'
   and c.reason = 'identical-charge'
   and ta.id = c.canonical_transaction_id
   and tb.id = c.duplicate_transaction_id
   and public.merchant_rule_squash(ta.merchant) = public.merchant_rule_squash(tb.merchant)
   and (
     (abs(tb.date - ta.date) >= 1
      and public.separate_learned_count(c.household_id, ta.merchant, ta.amount_cents, ta.card_suffix) >= 1)
     or
     (tb.date = ta.date
      and public.separate_learned_count(c.household_id, ta.merchant, ta.amount_cents, ta.card_suffix) >= 3)
   );
