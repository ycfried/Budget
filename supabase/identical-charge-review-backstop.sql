-- identical-charge-review-backstop.sql — owner rule, Nov 29, 2026.
--
-- PURPOSE (owner, Nov 29 — AMAZON $5.30 case): two $5.30 charges
-- (Nov 23 + Nov 24, both email alerts, same merchant, same amount,
-- same card) are two rows the owner wants flagged as possible
-- duplicates for review — and the same rule covers two identical
-- Plaid purchases (the Nov 26 $9.53 pair: flag for review, NEVER
-- auto-resolve). The ingestion-time detector (canonical.ts
-- flagLookalikes pass 3) flags such pairs as they arrive; this file
-- is the server sweep so pairs that arrived BEFORE the rule existed
-- are caught too.
--
-- WHAT IT DOES: backstop_identical_charge_duplicates(p_household_id)
-- walks every live identical-charge pair in the household — same
-- merchant (identical squash), same signed amount, same card, dates
-- within 30 days of each other — and inserts a duplicate_candidates
-- row (reason 'identical-charge', status 'pending'). Review-flagging
-- ONLY: nothing here merges, excludes, or deletes anything. The
-- Review page reads duplicate_candidates with status='pending', so
-- a flagged pair appears in Possible Duplicates with no app change.
--
-- SAFEGUARDS (same as the TypeScript detector — keep in step):
--   * TOIREMORG NEVER flags: any pair where either merchant
--     contains 'TOIREMORG' is skipped outright — owner ruling
--     Nov 3: the $2 bank "TOIREMORG" and $2 email "TOIREMORG
--     CHARITY" rows are TWO real gifts, never merge, never flag.
--   * DISMISSED PAIRS NEVER RE-FLAG: a pair with ANY
--     duplicate_candidates row (any status, either direction) is
--     skipped. Tapping "Separate" in Review sets status=
--     'separate', so a dismissed pair stays dismissed forever
--     (reopen_duplicate_candidate is the deliberate undo).
--   * Card suffix: equal, or either side '0000' (unknown, not a
--     different card — same rule as plaid-sync step 3b and the
--     auto-merge). Two rows on DIFFERENT known cards are two real
--     purchases and never flag.
--   * Only live rows (excluded=false, state not 'excluded' /
--     'reversed'); only dates >= 2026-11-01 (the app's Nov 1
--     floor).
--   * Idempotent: re-running finds the candidate rows it just
--     wrote and flags 0 new pairs.
--
-- WHEN IT RUNS: plaid-sync calls it best-effort after every
-- successful sync (next to backstop_similar_name_duplicates), so a
-- pair the ingestion-time flag missed surfaces within a day. A
-- missing SQL apply never fails the sync (the call logs and
-- continues).
--
-- DEPENDS ON: dedupe-review-queue.sql (duplicate_candidates) and
-- merchant-rules.sql (merchant_rule_squash).
--
-- APPLY: run this file in the Supabase dashboard SQL editor
-- (project "Budget"). Then run once for the household to sweep what
-- is already there:
--   select * from backstop_identical_charge_duplicates('647d1f23-606f-43af-92e5-1de2f1f34377');
-- (Live household id above. The live AMAZON $5.30 pair — Nov 23 +
-- Nov 24, both amex_alert — is flagged by that first run; the
-- $9.53 pair already has a 'separate' candidate, so it is NOT
-- re-flagged.)

create or replace function public.backstop_identical_charge_duplicates(p_household_id uuid)
returns table (pairs_flagged integer)
language plpgsql
security definer
set search_path = public
as $$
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
       and abs(t2.date - t1.date) <= 30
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
$$;
