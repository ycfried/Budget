-- Refund names-differ merge (Dec 15, 2026 — AMAZON bank refund
-- -$148.28 vs AMERICANEXPRESS.COM email refund, same card/date).
-- Issuer alerts can name the issuer/marketplace instead of the
-- bank merchant, so relatedness fails. For REFUNDS ONLY: exact
-- amount + exact known card + kind refund + date within 2 days +
-- exactly ONE dissimilar bank/email counterpart merges (bank kept,
-- email shell hidden via merge_bank_email_pair). Ambiguity flags
-- Review as before; charges keep flag-only dissimilar behavior.
-- Idempotent create-or-replace of the two try_auto_merge_*
-- functions (bodies from bank-email-alias-on-merge.sql + refund
-- branch). Safe to re-run.

CREATE OR REPLACE FUNCTION public.try_auto_merge_bank_email(p_bank_txn_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_bank public.transactions%rowtype;
  v_match record;
  v_count integer;
  v_flag record;
  v_flagged integer;
  v_n integer;
begin
  select * into v_bank from public.transactions where id = p_bank_txn_id;
  if not found then return 'not-found'; end if;
  if v_bank.source <> 'plaid' then return 'not-bank-row'; end if;
  if v_bank.excluded or v_bank.state = 'excluded' then return 'blocked: bank row excluded'; end if;
  -- Candidate email rows: same household + amount + kind + date
  -- within 2 days. The merchant/card checks run per candidate in
  -- bank_email_merge_check; count the CHECK-PASSING ones, not the
  -- raw matches, so an unrelated same-amount row cannot make a
  -- genuine pair look ambiguous.
  select count(*) into v_count
    from public.transactions e
   where e.household_id = v_bank.household_id
     and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
          'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
     and e.amount_cents = v_bank.amount_cents
     and (e.kind = v_bank.kind
          or (e.kind in ('charge', 'expense', 'charity') and v_bank.kind in ('charge', 'expense', 'charity')))
     and abs(e.date - v_bank.date) <= 2
     and public.bank_email_merge_check(p_bank_txn_id, e.id, false) = 'ok';
  if v_count = 0 then
    -- Dissimilar-name flag (Dec 2, 2026 - COMCAST/XFINITY): a bank
    -- row and an email row for the same purchase can wear entirely
    -- different merchant names, so the relatedness check never
    -- passes and no candidate ever exists - the owner found the
    -- pair by eye in the Transactions list. Flag each such pair
    -- for Review (pending candidate, reason
    -- 'bank-email-names-differ'). FLAGGED ONLY - never
    -- auto-merged (owner rule Nov 29). Same household + amount +
    -- kind-rule + date within 2 days + card rule as the merge
    -- check, minus merchant relatedness. TOIREMORG pairs are
    -- excluded (owner ruling Nov 3: two real gifts, never a pair),
    -- as are pairs with any prior candidate row (either
    -- orientation) and excluded rows.
    if v_bank.kind = 'refund' and v_bank.amount_cents < 0 and btrim(v_bank.card_suffix::text) <> '0000' then
      select count(*) into v_count
        from public.transactions e
       where e.household_id = v_bank.household_id
         and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
              'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
         and e.amount_cents = v_bank.amount_cents and e.kind = 'refund'
         and abs(e.date - v_bank.date) <= 2
         and btrim(e.card_suffix::text) = btrim(v_bank.card_suffix::text)
         and not e.excluded and e.state not in ('excluded', 'reversed')
         and position('TOIREMORG' in public.merchant_rule_key(e.merchant)) = 0
         and not exists (select 1 from public.duplicate_candidates c
                          where (c.canonical_transaction_id = p_bank_txn_id and c.duplicate_transaction_id = e.id)
                             or (c.canonical_transaction_id = e.id and c.duplicate_transaction_id = p_bank_txn_id));
      if v_count = 1 then
        select e.id into v_match from public.transactions e
         where e.household_id = v_bank.household_id
           and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
                'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
           and e.amount_cents = v_bank.amount_cents and e.kind = 'refund'
           and abs(e.date - v_bank.date) <= 2
           and btrim(e.card_suffix::text) = btrim(v_bank.card_suffix::text)
           and not e.excluded and e.state not in ('excluded', 'reversed')
         order by e.created_at asc limit 1;
        perform public.merge_bank_email_pair(p_bank_txn_id, v_match.id, 'refund-names-differ');
        return 'merged:' || v_match.id::text;
      end if;
    end if;
    v_flagged := 0;
    for v_flag in
      select e.id as email_id, e.merchant as email_merchant
        from public.transactions e
       where e.household_id = v_bank.household_id
         and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
              'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
         and e.amount_cents = v_bank.amount_cents
         and (e.kind = v_bank.kind
              or (e.kind in ('charge', 'expense', 'charity') and v_bank.kind in ('charge', 'expense', 'charity')))
         and abs(e.date - v_bank.date) <= 2
         and (e.card_suffix = v_bank.card_suffix or e.card_suffix = '0000' or v_bank.card_suffix = '0000')
         and not e.excluded and e.state not in ('excluded', 'reversed')
         and position('TOIREMORG' in public.merchant_rule_key(e.merchant)) = 0
         and position('TOIREMORG' in public.merchant_rule_key(v_bank.merchant)) = 0
         and not public.merchants_related_for_merge(v_bank.household_id, v_bank.merchant, e.merchant,
               btrim(v_bank.card_suffix::text), btrim(e.card_suffix::text))
         and not exists (select 1 from public.duplicate_candidates c
                          where (c.canonical_transaction_id = p_bank_txn_id and c.duplicate_transaction_id = e.id)
                             or (c.canonical_transaction_id = e.id and c.duplicate_transaction_id = p_bank_txn_id))
       order by e.created_at asc
    loop
      insert into public.duplicate_candidates
        (household_id, canonical_transaction_id, duplicate_transaction_id, reason,
         merchant_a, merchant_b, status, resolution_note)
      values (v_bank.household_id, p_bank_txn_id, v_flag.email_id, 'bank-email-names-differ',
              v_bank.merchant, v_flag.email_merchant, 'pending',
              'Same date, amount, and card, but the merchant names differ - needs a human decision. Never auto-merged.')
      on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
      get diagnostics v_n = row_count;
      v_flagged := v_flagged + v_n;
    end loop;
    if v_flagged > 0 then return 'flagged-dissimilar:' || v_flagged::text; end if;
    return 'no-match';
  end if;
  if v_count > 1 then
    -- Ambiguous: refuse to guess. Surface the first matching pair
    -- in Review as a pending candidate so a human decides.
    select e.id into v_match
      from public.transactions e
     where e.household_id = v_bank.household_id
       and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
            'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
       and e.amount_cents = v_bank.amount_cents
       and (e.kind = v_bank.kind
            or (e.kind in ('charge', 'expense', 'charity') and v_bank.kind in ('charge', 'expense', 'charity')))
       and abs(e.date - v_bank.date) <= 2
       and public.bank_email_merge_check(p_bank_txn_id, e.id, false) = 'ok'
     order by e.created_at asc limit 1;
    insert into public.duplicate_candidates
      (household_id, canonical_transaction_id, duplicate_transaction_id, reason,
       merchant_a, merchant_b, status, resolution_note)
    values (v_bank.household_id, p_bank_txn_id, v_match.id, 'auto-merge-ambiguous',
            v_bank.merchant,
            (select merchant from public.transactions where id = v_match.id),
            'pending',
            'Auto-merge refused: more than one email row matches this bank row; needs a human decision.')
    on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
    return 'ambiguous';
  end if;
  select e.id into v_match
    from public.transactions e
   where e.household_id = v_bank.household_id
     and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
          'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
     and e.amount_cents = v_bank.amount_cents
     and (e.kind = v_bank.kind
          or (e.kind in ('charge', 'expense', 'charity') and v_bank.kind in ('charge', 'expense', 'charity')))
     and abs(e.date - v_bank.date) <= 2
     and public.bank_email_merge_check(p_bank_txn_id, e.id, false) = 'ok'
   order by e.created_at asc limit 1;
  perform public.merge_bank_email_pair(p_bank_txn_id, v_match.id, 'auto-merge');
  return 'merged:' || v_match.id::text;
end;
$function$;

revoke execute on function public.try_auto_merge_bank_email(uuid) from public;
revoke execute on function public.try_auto_merge_bank_email(uuid) from authenticated;
revoke execute on function public.try_auto_merge_bank_email(uuid) from anon;
grant execute on function public.try_auto_merge_bank_email(uuid) to service_role;

-- 4. try_auto_merge_email_row (+ dissimilar-name flag branch, mirror of §3)
CREATE OR REPLACE FUNCTION public.try_auto_merge_email_row(p_email_txn_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_email public.transactions%rowtype;
  v_match record;
  v_count integer;
  v_flag record;
  v_flagged integer;
  v_n integer;
begin
  select * into v_email from public.transactions where id = p_email_txn_id;
  if not found then return 'not-found'; end if;
  if v_email.source not in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
      'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert') then
    return 'not-email-row';
  end if;
  if v_email.excluded or v_email.state = 'excluded' then return 'blocked: email row excluded'; end if;
  select count(*) into v_count
    from public.transactions b
   where b.household_id = v_email.household_id
     and b.source = 'plaid'
     and b.amount_cents = v_email.amount_cents
     and (b.kind = v_email.kind
          or (b.kind in ('charge', 'expense', 'charity') and v_email.kind in ('charge', 'expense', 'charity')))
     and abs(b.date - v_email.date) <= 2
     and public.bank_email_merge_check(b.id, p_email_txn_id, false) = 'ok';
  if v_count = 0 then
    -- Dissimilar-name flag (Dec 3, 2026 — mirror of the bank-side
    -- branch): an email row whose bank twin wears an entirely
    -- different merchant name never auto-merges, so flag each such
    -- pair for Review (reason 'bank-email-names-differ').
    -- FLAGGED ONLY - never auto-merged (owner rule Nov 29).
    -- TOIREMORG pairs are excluded (owner ruling Nov 3).
    if v_email.kind = 'refund' and v_email.amount_cents < 0 and btrim(v_email.card_suffix::text) <> '0000' then
      select count(*) into v_count
        from public.transactions b
       where b.household_id = v_email.household_id
         and b.source = 'plaid'
         and b.amount_cents = v_email.amount_cents and b.kind = 'refund'
         and abs(b.date - v_email.date) <= 2
         and btrim(b.card_suffix::text) = btrim(v_email.card_suffix::text)
         and not b.excluded and b.state not in ('excluded', 'reversed')
         and position('TOIREMORG' in public.merchant_rule_key(b.merchant)) = 0
         and not exists (select 1 from public.duplicate_candidates c
                          where (c.canonical_transaction_id = b.id and c.duplicate_transaction_id = p_email_txn_id)
                             or (c.canonical_transaction_id = p_email_txn_id and c.duplicate_transaction_id = b.id));
      if v_count = 1 then
        select b.id into v_match from public.transactions b
         where b.household_id = v_email.household_id
           and b.source = 'plaid'
           and b.amount_cents = v_email.amount_cents and b.kind = 'refund'
           and abs(b.date - v_email.date) <= 2
           and btrim(b.card_suffix::text) = btrim(v_email.card_suffix::text)
           and not b.excluded and b.state not in ('excluded', 'reversed')
         order by b.created_at asc limit 1;
        perform public.merge_bank_email_pair(v_match.id, p_email_txn_id, 'refund-names-differ');
        return 'merged:' || v_match.id::text;
      end if;
    end if;
    v_flagged := 0;
    for v_flag in
      select b.id as bank_id, b.merchant as bank_merchant
        from public.transactions b
       where b.household_id = v_email.household_id
         and b.source = 'plaid'
         and b.amount_cents = v_email.amount_cents
         and (b.kind = v_email.kind
              or (b.kind in ('charge', 'expense', 'charity') and v_email.kind in ('charge', 'expense', 'charity')))
         and abs(b.date - v_email.date) <= 2
         and (b.card_suffix = v_email.card_suffix or b.card_suffix = '0000' or v_email.card_suffix = '0000')
         and not b.excluded and b.state not in ('excluded', 'reversed')
         and position('TOIREMORG' in public.merchant_rule_key(b.merchant)) = 0
         and position('TOIREMORG' in public.merchant_rule_key(v_email.merchant)) = 0
         and not public.merchants_related_for_merge(v_email.household_id, b.merchant, v_email.merchant,
               btrim(b.card_suffix::text), btrim(v_email.card_suffix::text))
         and not exists (select 1 from public.duplicate_candidates c
                          where (c.canonical_transaction_id = b.id and c.duplicate_transaction_id = p_email_txn_id)
                             or (c.canonical_transaction_id = p_email_txn_id and c.duplicate_transaction_id = b.id))
       order by b.created_at asc
    loop
      insert into public.duplicate_candidates
        (household_id, canonical_transaction_id, duplicate_transaction_id, reason,
         merchant_a, merchant_b, status, resolution_note)
      values (v_email.household_id, v_flag.bank_id, p_email_txn_id, 'bank-email-names-differ',
              v_flag.bank_merchant, v_email.merchant, 'pending',
              'Same date, amount, and card, but the merchant names differ - needs a human decision. Never auto-merged.')
      on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
      get diagnostics v_n = row_count;
      v_flagged := v_flagged + v_n;
    end loop;
    if v_flagged > 0 then return 'flagged-dissimilar:' || v_flagged::text; end if;
    return 'no-match';
  end if;
  if v_count > 1 then
    select b.id, b.merchant into v_match
      from public.transactions b
     where b.household_id = v_email.household_id
       and b.source = 'plaid'
       and b.amount_cents = v_email.amount_cents
       and (b.kind = v_email.kind
            or (b.kind in ('charge', 'expense', 'charity') and v_email.kind in ('charge', 'expense', 'charity')))
       and abs(b.date - v_email.date) <= 2
       and public.bank_email_merge_check(b.id, p_email_txn_id, false) = 'ok'
     order by b.created_at asc limit 1;
    insert into public.duplicate_candidates
      (household_id, canonical_transaction_id, duplicate_transaction_id, reason,
       merchant_a, merchant_b, status, resolution_note)
    values (v_email.household_id, v_match.id, p_email_txn_id, 'auto-merge-ambiguous',
            v_match.merchant,
            v_email.merchant,
            'pending',
            'Auto-merge refused: more than one bank row matches this email row; needs a human decision.')
    on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
    return 'ambiguous';
  end if;
  select b.id into v_match
    from public.transactions b
   where b.household_id = v_email.household_id
     and b.source = 'plaid'
     and b.amount_cents = v_email.amount_cents
     and (b.kind = v_email.kind
          or (b.kind in ('charge', 'expense', 'charity') and v_email.kind in ('charge', 'expense', 'charity')))
     and abs(b.date - v_email.date) <= 2
     and public.bank_email_merge_check(b.id, p_email_txn_id, false) = 'ok'
   order by b.created_at asc limit 1;
  perform public.merge_bank_email_pair(v_match.id, p_email_txn_id, 'auto-merge-email-tagged');
  return 'merged:' || v_match.id::text;
end;
$function$;

revoke execute on function public.try_auto_merge_email_row(uuid) from public;
revoke execute on function public.try_auto_merge_email_row(uuid) from authenticated;
revoke execute on function public.try_auto_merge_email_row(uuid) from anon;
grant execute on function public.try_auto_merge_email_row(uuid) to service_role;

-- Sender/issuer domains are never merchants and never alias
-- evidence (Dec 15, 2026): merging AMAZON with an
-- AMERICANEXPRESS.COM email shell must not teach
-- AMAZON <-> AMERICANEXPRESS.COM, or every later Amex alert
-- looks related to Amazon.
create or replace function public.is_sender_domain_merchant(p_merchant text)
returns boolean language sql immutable set search_path = public as $$
  select lower(regexp_replace(btrim(coalesce(p_merchant,'')), '^www\.', '')) in (
    'americanexpress.com','amex.com','chase.com','jpmorganchase.com',
    'bankofamerica.com','bofa.com','wellsfargo.com','citi.com',
    'citibank.com','capitalone.com','discover.com','usbank.com',
    'pnc.com','td.com','tdbank.com')
$$;

create or replace function public.merchants_related_for_merge(
  p_household_id uuid, p_merchant_a text, p_merchant_b text,
  p_suffix_a text, p_suffix_b text)
returns boolean language sql stable set search_path = public as $$
  select not public.is_sender_domain_merchant(p_merchant_a)
     and not public.is_sender_domain_merchant(p_merchant_b)
     and (
    public.merchant_rule_squash(p_merchant_a) = public.merchant_rule_squash(p_merchant_b)
    or (length(public.merchant_rule_squash(p_merchant_a)) >= 2
        and length(public.merchant_rule_squash(p_merchant_b)) >= 2
        and (position(public.merchant_rule_squash(p_merchant_b) in public.merchant_rule_squash(p_merchant_a)) > 0
             or position(public.merchant_rule_squash(p_merchant_a) in public.merchant_rule_squash(p_merchant_b)) > 0))
    or exists (select 1 from public.merchant_aliases a
                where a.household_id = p_household_id
                  and ((public.merchant_rule_squash(a.name_a) = public.merchant_rule_squash(p_merchant_a)
                        and public.merchant_rule_squash(a.name_b) = public.merchant_rule_squash(p_merchant_b))
                       or (public.merchant_rule_squash(a.name_a) = public.merchant_rule_squash(p_merchant_b)
                           and public.merchant_rule_squash(a.name_b) = public.merchant_rule_squash(p_merchant_a))))
    or exists (select 1
                 from public.merchant_rule_match(p_household_id, p_merchant_a, p_suffix_a) ma
                 join public.merchant_rule_match(p_household_id, p_merchant_b, p_suffix_b) mb
                   on ma.display_name = mb.display_name))
$$;

create or replace function public.merchants_related_for_merge(
  p_household_id uuid, p_merchant_a text, p_merchant_b text)
returns boolean language sql stable set search_path = public as $$
  select public.merchants_related_for_merge(p_household_id, p_merchant_a, p_merchant_b, null, null)
$$;

CREATE OR REPLACE FUNCTION public.carry_merge_state(p_keep_id uuid, p_fold_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_keep public.transactions%rowtype;
  v_fold public.transactions%rowtype;
  v_carried text[] := '{}';
  v_n integer;
  v_na text;
  v_nb text;
begin
  select * into v_keep from public.transactions where id = p_keep_id for update;
  if not found then raise exception 'carry_merge_state: kept row not found'; end if;
  select * into v_fold from public.transactions where id = p_fold_id for update;
  if not found then raise exception 'carry_merge_state: folded row not found'; end if;
  if v_keep.household_id <> v_fold.household_id then
    raise exception 'carry_merge_state: rows belong to different households';
  end if;

  -- Row columns, kept-row-wins. v_keep / v_fold are the pre-update
  -- snapshots, so the "carried" checks below compare old-kept vs fold.
  update public.transactions
     set event_fund_id = coalesce(event_fund_id, v_fold.event_fund_id),
         fund_allocation_cents = case when coalesce(fund_allocation_cents, 0) = 0
                                       then coalesce(v_fold.fund_allocation_cents, 0)
                                       else fund_allocation_cents end,
         p2p_method = coalesce(p2p_method, v_fold.p2p_method),
         logo_url = coalesce(logo_url, v_fold.logo_url),
         original_purchase_id = coalesce(original_purchase_id, v_fold.original_purchase_id)
   where id = p_keep_id;
  if v_keep.event_fund_id is null and v_fold.event_fund_id is not null then
    v_carried := array_append(v_carried, 'event_fund_id');
  end if;
  if coalesce(v_keep.fund_allocation_cents, 0) = 0 and coalesce(v_fold.fund_allocation_cents, 0) > 0 then
    v_carried := array_append(v_carried, 'fund_allocation_cents');
  end if;
  if v_keep.p2p_method is null and v_fold.p2p_method is not null then
    v_carried := array_append(v_carried, 'p2p_method');
  end if;
  if v_keep.logo_url is null and v_fold.logo_url is not null then
    v_carried := array_append(v_carried, 'logo_url');
  end if;
  if v_keep.original_purchase_id is null and v_fold.original_purchase_id is not null then
    v_carried := array_append(v_carried, 'original_purchase_id');
  end if;

  -- Expense (Dec 1, 2026 — expense-aware merge): the folded row may
  -- be an expense (rule- or manually tagged) while the kept row is a
  -- plain charge for the SAME purchase. Only the expense case crosses
  -- kinds (bank_email_merge_check enforces that upstream). The kept
  -- row takes kind='expense' so the purchase still reads as an
  -- expense everywhere, and its RecurringExpense record re-points
  -- to the kept row — never duplicated (one record per merchant).
  -- Kept-row-wins: if the kept row already has its own expense
  -- record, the folded row's is redundant and is dropped.
  -- NOTE on refund links: repoint_refund_links only accepts a
  -- charge/fund_charge target, so once the kept row becomes an
  -- expense, merge_bank_email_pair's guard unlinks (rather than
  -- re-points) refunds that pointed at the folded row — consistent
  -- with tag_transaction_expense, which clears the refund link when
  -- a row is tagged an expense.
  if v_fold.kind = 'expense' and v_keep.kind = 'charge' then
    update public.transactions set kind = 'expense' where id = p_keep_id;
    v_carried := array_append(v_carried, 'kind=expense');
  end if;
  -- Charity (Dec 2, 2026 — charity-aware merge): same shape as
  -- expense. The folded row may be a charity gift (marked via
  -- mark_transaction_charity) while the kept row is a plain charge
  -- for the SAME purchase. Only the charity case crosses kinds
  -- (bank_email_merge_check enforces that upstream). The kept row
  -- takes kind='charity' so the gift is not lost with the fold.
  -- Kept-row-wins: if the kept row already carries its own kind
  -- (charity, expense, or anything else), it is untouched.
  if v_fold.kind = 'charity' and v_keep.kind = 'charge' then
    update public.transactions set kind = 'charity' where id = p_keep_id;
    v_carried := array_append(v_carried, 'kind=charity');
  end if;
  select count(*) into v_n from public.recurring_expenses where transaction_id = p_keep_id;
  if v_n = 0 then
    update public.recurring_expenses set transaction_id = p_keep_id where transaction_id = p_fold_id;
    get diagnostics v_n = row_count;
    if v_n > 0 then v_carried := array_append(v_carried, 'recurring_expenses(' || v_n::text || ')'); end if;
  else
    delete from public.recurring_expenses where transaction_id = p_fold_id;
    get diagnostics v_n = row_count;
    if v_n > 0 then v_carried := array_append(v_carried, 'recurring_expenses(dropped ' || v_n::text || ' redundant)'); end if;
  end if;

  -- Split allocations: move only when the kept row has none of its own.
  -- (Kept-row-wins: if both rows were split, the folded row's split
  -- stays pointing at the excluded row rather than overwriting.)
  select count(*) into v_n from public.split_allocations where transaction_id = p_keep_id;
  if v_n = 0 then
    update public.split_allocations set transaction_id = p_keep_id where transaction_id = p_fold_id;
    get diagnostics v_n = row_count;
    if v_n > 0 then v_carried := array_append(v_carried, 'split_allocations(' || v_n::text || ')'); end if;
  end if;

  -- Split-refund reviews: the review follows the split purchase, and a
  -- folded refund row follows its own review. The open-item unique index
  -- is on refund_transaction_id, so re-pointing split_transaction_id can
  -- never conflict; re-pointing refund_transaction_id is guarded (a
  -- pending item is skipped when the kept row already has one, so the
  -- unique index can never be violated — a decided item moves freely).
  update public.split_refund_review_items set split_transaction_id = p_keep_id where split_transaction_id = p_fold_id;
  get diagnostics v_n = row_count;
  if v_n > 0 then v_carried := array_append(v_carried, 'split_refund_review_items.split(' || v_n::text || ')'); end if;
  update public.split_refund_review_items set refund_transaction_id = p_keep_id
   where refund_transaction_id = p_fold_id
     and (status <> 'pending'
          or not exists (select 1 from public.split_refund_review_items s2
                          where s2.refund_transaction_id = p_keep_id and s2.status = 'pending'));
  get diagnostics v_n = row_count;
  if v_n > 0 then v_carried := array_append(v_carried, 'split_refund_review_items.refund(' || v_n::text || ')'); end if;

  -- Pending/split fund requests: a request still to be decided must act
  -- on the live row — approve_and_allocate writes fund_allocation_cents
  -- onto v_req.transaction_id. Decided requests stay as history.
  update public.fund_requests set transaction_id = p_keep_id
   where transaction_id = p_fold_id and status in ('pending', 'split');
  get diagnostics v_n = row_count;
  if v_n > 0 then v_carried := array_append(v_carried, 'fund_requests(' || v_n::text || ')'); end if;

  -- Pending P2P review items: the question follows the live row. Guard
  -- against a pending item already naming the kept row.
  update public.p2p_review_items set transaction_id = p_keep_id
   where transaction_id = p_fold_id and status = 'pending'
     and not exists (select 1 from public.p2p_review_items p2
                      where p2.transaction_id = p_keep_id and p2.status = 'pending');
  get diagnostics v_n = row_count;
  if v_n > 0 then v_carried := array_append(v_carried, 'p2p_review_items(' || v_n::text || ')'); end if;

  -- Alias on merge (Dec 2, 2026 - COMCAST/XFINITY prevention,
  -- owner: "a way to make sure this doesn't happen when creating
  -- rules for email charges that later show up from bank"): when
  -- the kept and folded rows wear different merchant spellings
  -- (squash forms differ - UPPER + strip every non-alphanumeric),
  -- record the pair as the same merchant so the rule taught from
  -- one spelling covers the other going forward. A later pair with
  -- the same two spellings auto-merges (merchants_related_for_merge
  -- consults aliases), refund suggestions match, and the Merchants
  -- page groups them. No alias when the squash forms are equal -
  -- those names already match. No alias for TOIREMORG pairs (owner
  -- ruling Nov 3: two real gifts, never a pair). Idempotent: the
  -- (household_id, name_a, name_b) unique pair + on-conflict
  -- do-nothing means re-running the carry (backfill) never
  -- duplicates. Names are stored in merchant_rule_key form (the
  -- existing alias convention: UPPER, trimmed, whitespace
  -- collapsed), ordered name_a < name_b. confirmed_by is the
  -- resolving admin when the caller is an authenticated user
  -- (manual Review merge); NULL when the merge is system-driven
  -- (auto-merge runs as service_role, no JWT).
  -- NOTE: the alias does NOT rewrite the kept row's display name.
  -- merchant_rule_match (server) does NOT consult aliases for
  -- display, but MerchantDisplayName (app) DOES since Dec 2 — a
  -- kept bank row shows the email rule's display name when an alias
  -- links the spellings. The alias is relatedness evidence, not a
  -- rename.
  if public.merchant_rule_squash(v_keep.merchant) <> public.merchant_rule_squash(v_fold.merchant)
     and not public.is_sender_domain_merchant(v_keep.merchant)
     and not public.is_sender_domain_merchant(v_fold.merchant)
     and position('TOIREMORG' in public.merchant_rule_squash(v_keep.merchant)) = 0
     and position('TOIREMORG' in public.merchant_rule_squash(v_fold.merchant)) = 0 then
    v_na := public.merchant_rule_key(v_keep.merchant);
    v_nb := public.merchant_rule_key(v_fold.merchant);
    if v_na <> '' and v_nb <> '' and v_na <> v_nb then
      if v_na > v_nb then
        insert into public.merchant_aliases (household_id, name_a, name_b, confirmed_by)
          values (v_keep.household_id, v_nb, v_na, auth.uid())
          on conflict (household_id, name_a, name_b) do nothing;
      else
        insert into public.merchant_aliases (household_id, name_a, name_b, confirmed_by)
          values (v_keep.household_id, v_na, v_nb, auth.uid())
          on conflict (household_id, name_a, name_b) do nothing;
      end if;
      get diagnostics v_n = row_count;
      if v_n > 0 then v_carried := array_append(v_carried, 'merchant_alias(' || v_na || ' / ' || v_nb || ')'); end if;
    end if;
  end if;

  if array_length(v_carried, 1) > 0 then
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (v_keep.household_id, null, 'system (merge-carry)', 'Merge state carried',
            'Carried user-applied state from folded row ' || p_fold_id::text
            || ' (' || coalesce(v_fold.merchant, '') || ') to kept row ' || p_keep_id::text
            || ' (' || coalesce(v_keep.merchant, '') || '): ' || array_to_string(v_carried, ', ') || '.');
    return array_to_string(v_carried, ', ');
  end if;
  return 'none';
end;
$function$;

revoke execute on function public.carry_merge_state(uuid, uuid) from public;
revoke execute on function public.carry_merge_state(uuid, uuid) from authenticated;
revoke execute on function public.carry_merge_state(uuid, uuid) from anon;
grant execute on function public.carry_merge_state(uuid, uuid) to service_role;

