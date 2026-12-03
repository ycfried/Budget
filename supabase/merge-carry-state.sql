-- merge-carry-state.sql — Bank+Email merge carries user-applied state (owner, Dec 1, 2026).
--
-- OWNER RULE (Dec 1, 2026 — "In general if anything was applied to an email
-- transaction it should merge with the bank one, no?"): when a Bank+Email
-- merge folds an email row into a bank row, ALL user-applied state on the
-- email row must survive on the bank row. Before this file, the merge only
-- excluded the email row — a fund tag, a P2P marker, a fund cover, a split,
-- a pending fund request, a pending P2P review item, or a refund link
-- applied to the email row was silently lost. Concrete case: MACKENZIE
-- CHILDS $233.69, Dec 1, 2026 — the email row was tagged to the Chanuka
-- fund; the bank row arrived untagged and the tag died with the fold.
--
-- TWO FOLD PATHS — only one needed this fix:
--   (a) Hash claim (plaid-sync upsert steps 3/3b, buildBankClaimUpdate):
--       the bank arrival UPDATES the email row in place (source flips to
--       'plaid', same row id), so all user state survives by construction.
--   (b) SQL merge (try_auto_merge_bank_email -> merge_bank_email_pair):
--       a NEW bank row is inserted and the email row is excluded. THIS file
--       fixes (b): merge_bank_email_pair now calls carry_merge_state before
--       excluding the email row, and gains the Build 68 refund-link guard
--       the manual path already had (the unconditional repoint aborted
--       the whole auto-merge for every non-charge pair — income, charity,
--       refund — because repoint_refund_links raises when its target is
--       not a live purchase). The manual Review merge
--       (resolve_duplicate_candidate 'merge') folds the same way, so it
--       calls the same helper.
--
-- CONFLICT RULE: the kept (bank/canonical) row's own value always wins.
-- A field is copied only when the kept row lacks it and the folded row
-- has it. The merge never overwrites a value the kept row already has,
-- and never deletes anything. The helper is idempotent: re-running it
-- after a carry finds nothing left to carry ('none').
--
-- FIELD LIST (verified against the live schema, not guessed):
--   Carried on the row (kept-row-wins):
--     event_fund_id          — event-fund tag (set_transaction_event_fund)
--     fund_allocation_cents  — Extra Fund cover amount (approve_and_allocate)
--     p2p_method             — P2P marker (set_transaction_p2p_method)
--     logo_url               — row logo (Plaid-supplied; email rows carry
--                              none in practice — copied only if present)
--     original_purchase_id   — a refund's link to its purchase
--                              (auto_link_refund)
--   Re-pointed to the kept row (folded -> kept):
--     split_allocations.transaction_id — only when the kept row has no
--                              allocations of its own (kept wins)
--     split_refund_review_items.split_transaction_id — the review follows
--                              the split purchase (pending + decided)
--     split_refund_review_items.refund_transaction_id — when the folded
--                              row IS the refund under review (guarded
--                              against the open-item unique index)
--     fund_requests.transaction_id — status pending/split only (decided
--                              requests stay as history on the folded row)
--     p2p_review_items.transaction_id — status pending only (guarded
--                              against a pending item already on the kept row)
--     refunds pointing AT the folded row (original_purchase_id = fold):
--                              repoint_refund_links — already called by
--                              merge_bank_email_pair (live) and by
--                              resolve_duplicate_candidate (guarded); NOT
--                              duplicated inside carry_merge_state.
--   Deliberately NOT carried:
--     kind — EXCEPT the expense case (Dec 1, 2026) and the charity
--            case (Dec 2, 2026): an email row tagged kind='expense'
--            or kind='charity' (rule or manual) folding into a
--            charge bank row is the SAME purchase, so the kept row
--            takes that kind (see the expense / charity blocks inside
--            carry_merge_state). Every OTHER kind mismatch still
--            refuses the merge upstream (bank_email_merge_check) —
--            a direct reclassification to any other kind makes the
--            kinds differ and the auto-merge refuses (ambiguity ->
--            human review); the manual merge keeps the canonical
--            row's kind.
--     merchant / amount / date / card_suffix / dedupe_hash / ids —
--            identity fields; the kept row is canonical by definition.
--     state / excluded — the merge itself manages these.
--     charity_income.transaction_id — NO action: the
--            trg_sync_charity_on_reclassify trigger reverses the folded
--            row's active accrual the moment it is excluded, and the
--            kept row accrues on its own via the ingest hook
--            (accrueCharityForIncomeTx after insert / on transition),
--            so exactly one active accrual survives.
--     recurring_expenses — an expense record on the folded row
--            re-points to the kept row (kept-row-wins: if the kept
--            row already has its own record, the folded row's is
--            redundant and is dropped, never duplicated). See the
--            expense block inside carry_merge_state.
--     merchant_rules (display name, fixed kind, P2P method, icon,
--            scope) — household-level, keyed by merchant; they apply
--            to both rows via squash matching, so nothing is lost.
--     duplicate_candidates rows naming the folded row in OTHER pairs —
--            left alone; the folded row still exists as evidence and a
--            human can still resolve those pairs.
--
-- DRIFT NOTE (Dec 1, 2026): the repo copies of merge_bank_email_pair
-- (auto-merge-bank-email.sql) and resolve_duplicate_candidate
-- (dedupe-review-queue.sql) were STALE vs live — live already had the
-- Nov 20 repoint_refund_links calls, the repo files did not. This file
-- is the live-applied home for both functions (based on the LIVE
-- definitions + the carry calls). Do NOT re-apply those two files
-- as-is: their merchants_related_for_merge / bank_email_merge_check
-- are also stale vs live (live has a 5-arg scope-aware relatedness).
-- Apply ONLY this file live.
--
-- EXPENSE-AWARE EXTENSION (Dec 1, 2026 — all-banks-expense-aware-merge):
-- carry_merge_state also carries kind='expense' + the RecurringExpense
-- record when the folded row is an expense and the kept row is a
-- charge. The kind-allowance itself lives in bank_email_merge_check
-- (supabase/all-banks-expense-aware-merge.sql).
--
-- CHARITY-AWARE EXTENSION (Dec 2, 2026 — owner: "These should be auto
-- merge?"): carry_merge_state also carries kind='charity' when the
-- folded row was marked as a charity gift (mark_transaction_charity)
-- and the kept row is a plain charge — same shape as expense, so the
-- marking is not lost with the fold. The kind-allowance lives in
-- bank_email_merge_check alongside expense. NOTE on refund links:
-- as with expense, once the kept row becomes kind='charity' it is no
-- longer a charge/fund_charge target, so merge_bank_email_pair's
-- guard unlinks (rather than re-points) refunds that pointed at the
-- folded row — consistent with tag_transaction_expense.
--
-- APPLY: via the Supabase dashboard SQL editor or the supabase_sql
-- helper, then run the backfill (section 3) and verify the Mackenzie
-- row (it must re-tag to the Chanuka fund dfa3455f-3409-432c-b3de-
-- bdfab3edf8f; Chanuka spent goes back to $269.68, $230.32 left).

-- 1. Shared carry helper. Kept-row-wins; idempotent; service-role only
-- (called internally by the two SECURITY DEFINER merge functions).
create or replace function public.carry_merge_state(p_keep_id uuid, p_fold_id uuid)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_keep public.transactions%rowtype;
  v_fold public.transactions%rowtype;
  v_carried text[] := '{}';
  v_n integer;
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
$$;
revoke execute on function public.carry_merge_state(uuid, uuid) from public;
revoke execute on function public.carry_merge_state(uuid, uuid) from authenticated;
revoke execute on function public.carry_merge_state(uuid, uuid) from anon;
grant execute on function public.carry_merge_state(uuid, uuid) to service_role;

-- 2. merge_bank_email_pair — REPLACEMENT, based on the LIVE definition
-- (which already had the Nov 20 repoint_refund_links call the repo file
-- lacked) + the carry call + the Build 68 refund-link guard (the
-- unconditional repoint aborted the merge for non-charge pairs).
-- Everything else is unchanged from live.
create or replace function public.merge_bank_email_pair(
  p_bank_id uuid, p_email_id uuid, p_reason text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_bank public.transactions%rowtype;
  v_email public.transactions%rowtype;
begin
  select * into v_bank from public.transactions where id = p_bank_id for update;
  select * into v_email from public.transactions where id = p_email_id for update;
  if not found then raise exception 'merge pair: row not found'; end if;
  -- Keep the bank row counted: if it was excluded (pending-queue
  -- pass only), bring it back to its prior state (or 'verified' when
  -- no prior state was recorded), not forced 'verified' — a pending
  -- bank row keeps its state.
  update public.transactions
     set excluded = false,
         state = case when state = 'excluded' then coalesce(pre_exclusion_state, 'verified') else state end,
         pre_exclusion_state = null
   where id = p_bank_id and (excluded or state = 'excluded');
  -- Merge-carry (owner, Dec 1, 2026): user-applied state on the email
  -- row survives on the kept bank row — fund tag, fund cover, P2P
  -- marker, logo, refund link, splits, pending requests/review items
  -- (see carry_merge_state above). Runs before the email row is
  -- excluded, while both rows are live.
  perform public.carry_merge_state(p_bank_id, p_email_id);
  update public.transactions
     set excluded = true,
         state = 'excluded',
         -- Build 30 fix (coordinator): snapshot the prior state
         -- like exclude_transaction does — without it,
         -- restore_transaction refuses the row ('cannot restore:
         -- no prior state recorded') and the merged row is
         -- unrestorable from Trash.
         pre_exclusion_state = case when v_email.state <> 'excluded' then v_email.state else v_email.pre_exclusion_state end,
         exclude_reason = 'Auto-merged into bank row ' || p_bank_id::text
           || ' (' || coalesce(v_bank.merchant, '') || '); same purchase, email alert kept as evidence, not deleted.'
   where id = p_email_id;
  -- Refund-link guard (Nov 20, 2026 — Walmart case): a refund may
  -- already link to the email row — it was the only live charge
  -- when the refund arrived. Excluding it without moving the link
  -- strands the refund on an excluded purchase, where it restores
  -- nothing. Move live linked refunds to the kept bank row.
  -- Build 68 guard (Nov 23, 2026 — Toiremorg charity case), mirrored
  -- from resolve_duplicate_candidate: repoint_refund_links RAISES
  -- when the target is not a live purchase, which aborted the whole
  -- auto-merge for every non-charge pair (income, charity, refund…).
  -- Only re-point when the bank row is a LIVE PURCHASE; otherwise
  -- unlink the email row's refunds so they can re-link or fall to
  -- the unlinked fallback, and let the merge proceed.
  if exists (select 1 from public.transactions
              where id = p_bank_id
                and kind in ('charge', 'fund_charge')
                and excluded is not true
                and state not in ('excluded', 'reversed')) then
    perform public.repoint_refund_links(p_email_id, p_bank_id);
  else
    perform public.repoint_refund_links(p_email_id, null);
  end if;
  insert into public.duplicate_candidates
    (household_id, canonical_transaction_id, duplicate_transaction_id, reason,
     merchant_a, merchant_b, status, resolution_note, resolved_at)
  values
    (v_bank.household_id, p_bank_id, p_email_id, coalesce(p_reason, 'auto-merge'),
     v_bank.merchant, v_email.merchant, 'merged',
     'Auto-merged Bank+Email duplicate (build 30): bank row kept, email row excluded as evidence, not deleted.', now())
  on conflict (canonical_transaction_id, duplicate_transaction_id) do nothing;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_bank.household_id, null, 'system (auto-merge)', 'Duplicate merged',
          'Auto-merged email row ' || p_email_id::text || ' (' || coalesce(v_email.merchant, '')
          || ' ' || coalesce(v_email.amount_cents, 0)::text || ' cents) into bank row '
          || p_bank_id::text || ' (' || coalesce(v_bank.merchant, '') || ' '
          || coalesce(v_bank.amount_cents, 0)::text
          || ' cents). Email row excluded, not deleted.');
  return p_email_id;
end;
$$;
revoke execute on function public.merge_bank_email_pair(uuid, uuid, text) from public;
revoke execute on function public.merge_bank_email_pair(uuid, uuid, text) from authenticated;
revoke execute on function public.merge_bank_email_pair(uuid, uuid, text) from anon;
grant execute on function public.merge_bank_email_pair(uuid, uuid, text) to service_role;

-- 3. resolve_duplicate_candidate — REPLACEMENT, based on the LIVE
-- definition (which already had the Nov 20 / Build 68 refund-link guard
-- the repo file lacked) + the carry call in the merge branch. The
-- separate branch is unchanged. Everything else is unchanged from live.
-- Closed-Week Guard (Dec 3, 2026, v1): gains p_confirm_closed_week
-- boolean DEFAULT false (old 4-arg form dropped first — CREATE OR
-- REPLACE cannot change a signature, and leaving the old form would
-- let 4-arg calls bypass the guard). The guard applies to the MERGE
-- branch only: merging excludes the duplicate row and can carry a
-- kind onto the kept row, so either row's week can move. 'Separate'
-- changes no transaction rows and is never guarded.
drop function if exists public.resolve_duplicate_candidate(uuid, text, text, boolean);
create or replace function public.resolve_duplicate_candidate(
  p_candidate_id uuid, p_action text, p_note text, p_remember_alias boolean default false, p_confirm_closed_week boolean default false)
returns void
language plpgsql
security definer
set search_path = public
as $$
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
    insert into audit_log (household_id, actor, actor_name, action, detail)
      values (v_cand.household_id, auth.uid(), 'admin', 'Duplicate kept separate',
              'Kept ' || v_cand.canonical_transaction_id::text || ' and '
              || v_cand.duplicate_transaction_id::text
              || ' as separate purchases. Note: ' || v_note);
    return;
  end if;
  raise exception 'unknown action: % (expected merge or separate)', p_action;
end;
$$;
revoke execute on function public.resolve_duplicate_candidate(uuid, text, text, boolean, boolean) from public;
grant execute on function public.resolve_duplicate_candidate(uuid, text, text, boolean, boolean) to authenticated;

-- 4. Backfill: apply the carry to every ALREADY-folded Bank+Email pair
-- (duplicate_candidates status='merged', canonical is the plaid row,
-- duplicate is an email-source row). Copies state only — it never
-- merges, un-merges, excludes, or deletes anything. Idempotent:
-- re-running finds 'none' everywhere. Pass a household id to limit
-- the pass, or null for all households.
create or replace function public.backfill_merge_state(p_household_id uuid default null)
returns table (candidate_id uuid, household_id uuid, bank_id uuid, email_id uuid, carried text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cand record;
  v_carried text;
begin
  for v_cand in
    select c.id, c.household_id, c.canonical_transaction_id, c.duplicate_transaction_id
      from public.duplicate_candidates c
      join public.transactions b on b.id = c.canonical_transaction_id
      join public.transactions e on e.id = c.duplicate_transaction_id
     where c.status = 'merged'
       and b.source = 'plaid'
       and e.source <> 'plaid'
       and (p_household_id is null or c.household_id = p_household_id)
     order by c.created_at asc
  loop
    v_carried := public.carry_merge_state(v_cand.canonical_transaction_id, v_cand.duplicate_transaction_id);
    candidate_id := v_cand.id;
    household_id := v_cand.household_id;
    bank_id := v_cand.canonical_transaction_id;
    email_id := v_cand.duplicate_transaction_id;
    carried := v_carried;
    return next;
  end loop;
end;
$$;
revoke execute on function public.backfill_merge_state(uuid) from public;
revoke execute on function public.backfill_merge_state(uuid) from authenticated;
revoke execute on function public.backfill_merge_state(uuid) from anon;
grant execute on function public.backfill_merge_state(uuid) to service_role;
