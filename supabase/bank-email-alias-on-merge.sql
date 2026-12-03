-- bank-email-alias-on-merge.sql - Prevent the next COMCAST/XFINITY
-- (owner, Dec 2, 2026: "a way to make sure this doesn't happen when
-- creating rules for email charges that later show up from bank").
--
-- THE CASE: the owner renamed an email row to XFINITY and made it an
-- expense (rule 48d84307, pattern "COMCAST XFINITY"); the bank row
-- later arrived as COMCAST. The pair never auto-merged (the
-- merchants do not squash-match) and no duplicate candidate ever
-- existed, so the owner spotted the double $14.95 by eye. The pair
-- was merged by hand and the alias COMCAST <-> COMCAST XFINITY was
-- added by hand. This file makes both steps automatic:
--
--   1. ALIAS ON MERGE (carry_merge_state): whenever a merge folds
--      one row into another and the two merchant squash forms
--      differ, the merge records the spellings as the same merchant
--      in merchant_aliases. Covers BOTH merge paths (auto-merge via
--      merge_bank_email_pair and manual Same Purchase via
--      resolve_duplicate_candidate) because both call the carry
--      helper, and the backfill too. The old p_remember_alias block
--      in resolve_duplicate_candidate is removed (the app stopped
--      sending it true when the toggle was removed Nov 30); the
--      parameter stays for API compatibility.
--   2. FLAG DISSIMILAR-NAME PAIRS (try_auto_merge_bank_email /
--      try_auto_merge_email_row): when a new row has no related
--      match, rows matching on household + amount + kind + date
--      (2 days) + card but with unrelated merchant names are
--      flagged as pending duplicate candidates (reason
--      'bank-email-names-differ') for Review. FLAGGED ONLY - never
--      auto-merged (owner rule Nov 29). TOIREMORG pairs are never
--      flagged (owner ruling Nov 3).
--
-- CANONICAL HOME (regenerated Dec 3, 2026, §2.2): this file is the
-- single live home for all four functions below, built from the LIVE
-- definitions (pg_get_functiondef, Dec 3, 2026) merged with the
-- Dec 2 alias/flag logic. The two halves used to live apart — the
-- alias file had alias, no charity; merge-carry-state.sql had
-- charity, no alias; all-banks-expense-aware-merge.sql had charity,
-- no flag — and each apply clobbered the other (Dec 3: live carry
-- had no merchant_aliases, live try_auto_merge had no flag). Do NOT
-- re-apply supabase/auto-merge-bank-email.sql,
-- supabase/dedupe-review-queue.sql, or the §1/§3 bodies of
-- supabase/merge-carry-state.sql, or the §2/§4 bodies of
-- supabase/all-banks-expense-aware-merge.sql — those files are
-- pointers to this one now. merge_bank_email_pair itself is
-- unchanged (it calls the carry helper); its live home stays
-- supabase/merge-carry-state.sql.
--
-- DISPLAY NOTE: merchant_rule_match (server) does NOT consult
-- aliases for display, but MerchantDisplayName (app) DOES since
-- Dec 2, 2026 — a kept bank row shows the email rule's display
-- name when an alias links the spellings. (An earlier version of
-- this note said neither consults aliases; the app side is stale
-- since Dec 2 — fixed Dec 3, 2026.) The alias is relatedness
-- evidence (future auto-merge, refund suggestions, Merchants
-- grouping), not a rename.
--
-- APPLY: live first via the supabase_sql helper (one function per
-- call), verify with pg_get_functiondef, then PR to main and merge.

-- 1. carry_merge_state (+ alias on merge)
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

-- 2. resolve_duplicate_candidate (p_remember_alias block removed; alias now via carry; N-F3 locked check)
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
  v_now date;
  v_cur_week date;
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
    -- N-F3 (Dec 3, 2026): locked weeks are REFUSED, not
    -- confirm-first — checked BEFORE the closed-week guard
    -- so a locked week can never be confirmed through.
    -- Either row's week can move on a merge. (The separate
    -- branch needs no check: it changes no transaction math.)
    v_now := (now() at time zone 'America/New_York')::date;
    v_cur_week := v_now - extract(dow from v_now)::int;
    if v_cur_week > (v_dup.date - extract(dow from v_dup.date)::int) + 35
       or v_cur_week > (v_canon.date - extract(dow from v_canon.date)::int) + 35 then
      raise exception 'week is locked: a locked-week transaction cannot be changed here';
    end if;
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

    -- Dec 2, 2026: the alias is now created unconditionally by
    -- carry_merge_state (called above) from the two transaction
    -- rows' merchants whenever their squash forms differ, so a
    -- Same Purchase tap in Review always teaches the spellings.
    -- The old p_remember_alias block is gone; the parameter stays
    -- in the signature for API compatibility (the app still sends
    -- it, always false since the Nov 30 toggle removal).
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
    return;
  end if;
  if p_action = 'separate' then
    if v_note is null then v_note := 'separate'; end if;
    update duplicate_candidates
      set status = 'separate', resolved_at = now(), resolved_by = auth.uid(), resolution_note = v_note
      where id = p_candidate_id;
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

revoke execute on function public.resolve_duplicate_candidate(uuid, text, text, boolean, boolean) from public;
grant execute on function public.resolve_duplicate_candidate(uuid, text, text, boolean, boolean) to authenticated;

-- 3. try_auto_merge_bank_email (+ dissimilar-name flag branch)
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
