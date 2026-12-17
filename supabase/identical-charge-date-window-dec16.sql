-- Identical-charge duplicate window (owner, Dec 16, 2026):
-- Abi's weekly CHABAD $250 charges (Nov 24 / Dec 1 / Dec 15)
-- were flagged as duplicates of each other. The backstop paired
-- identical merchant+amount+card rows up to 30 DAYS apart, so
-- every recurring weekly/monthly charge flagged against its
-- neighbours. A duplicate is the same purchase seen twice —
-- dates within 2 days (pending/posted drift). Recurring cadence
-- (7/14/28/30-day repeats) is exempt by construction.
-- Cleanup: pending identical-charge candidates whose pair is
-- >2 days apart resolve as 'separate' (never re-flagged).
-- Guarded: only pending, only identical-charge, only >2 days.

CREATE OR REPLACE FUNCTION public.backstop_identical_charge_duplicates(p_household_id uuid)
 RETURNS TABLE(pairs_flagged integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  loop
    -- Canonical: the Plaid row first (it receives posted updates),
    -- else the earlier-created row — same as pickCanonicalPair.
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

update public.duplicate_candidates dc
   set status = 'separate',
       resolution_note = 'Recurring charge — identical amount more than 2 days apart (Dec 16, 2026 cleanup)',
       resolved_at = now()
  from public.transactions a, public.transactions b
 where a.id = dc.canonical_transaction_id
   and b.id = dc.duplicate_transaction_id
   and dc.status = 'pending'
   and dc.reason = 'identical-charge'
   and abs(a.date - b.date) > 2;
