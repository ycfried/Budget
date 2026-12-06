-- Household Budget — Dec 3, 2026 audit fixes (server: merchants /
-- ingestion / review / auth). Applied live FIRST via the SQL tool,
-- then merged so the repo matches live exactly. Each section is the
-- full live function body (pg_get_functiondef) plus the audit fix,
-- so re-applying this file reproduces live state.
--
-- Contents:
--   §1  apply_merchant_rule_to_rows (3-arg): M-N5 clear direction +
--       M-P1 includes branch (matched CTE + expense block).
--   §2  merge_bank_email_pair: I-F4(a) kept provisional row -> verified.
--   §3  resolve_duplicate_candidate: I-F4(a) same flip, manual path.
--   §4  sweep_stale_provisional_transactions (NEW): I-F4(b) 30-day
--       staleness sweep for Plaid provisional rows. Dec 5, 2026
--       (B-1): merged-canonical exclusion — a decided purchase is
--       never auto-reversed (see §4 body).
--   §5  decide_split_refund_review: R-P8 admin-only.
--   §6  resolve_p2p_review_item: R-P10 household check on transaction.
--   §7  create_household: A-N3 name required, no default fallback.
--   §8  remove_household_member: A-P27 delete push_tokens.
--   §9  I-F6 plain non-unique dedupe_hash index (live apply).
--   §10 M-P14 delete the bad MORTGAGE cache row.

-- §1 apply_merchant_rule_to_rows: M-N5 + M-P1.
CREATE OR REPLACE FUNCTION public.apply_merchant_rule_to_rows(p_household_id uuid, p_rule_id uuid, p_old_display_name text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_rule public.merchant_rules%rowtype;
  v_count integer := 0;
begin
  select * into v_rule from public.merchant_rules where id = p_rule_id;
  if not found then raise exception 'merchant rule not found'; end if;
  if v_rule.household_id <> p_household_id then
    raise exception 'merchant rule belongs to another household';
  end if;
  with matched as (
    select t.id
      from public.transactions t
     where t.household_id = p_household_id
       and (v_rule.scope_suffixes is null
            or coalesce(cardinality(v_rule.scope_suffixes), 0) = 0
            or btrim(t.card_suffix::text) = any(v_rule.scope_suffixes))
       and (public.merchant_rule_key(t.merchant) = v_rule.pattern_key
         or (v_rule.match_type = 'prefix'
             and starts_with(public.merchant_rule_key(t.merchant), v_rule.pattern_key))
         or (v_rule.match_type = 'includes'
             and strpos(public.merchant_rule_squash(t.merchant), v_rule.pattern_squash) > 0)
         or public.merchant_rule_squash(t.merchant) = v_rule.pattern_squash
         -- OLD-DISPLAY MATCHING (Dec 2, 2026): rows this rule
         -- previously renamed wear the rule's PRE-UPDATE display
         -- name, not the bank name, so the bank-name branches
         -- above never see them. Match the pre-update name only —
         -- never the current display name (see header).
         or (p_old_display_name is not null
             and public.merchant_rule_key(t.merchant)
               = public.merchant_rule_key(p_old_display_name)))
  )
  update public.transactions t
     set merchant = v_rule.display_name,
         -- extensions.digest: pgcrypto lives in schema 'extensions'
         -- and this function sets search_path = public, so the
         -- unqualified digest() does not resolve (live bug, Nov 15).
         dedupe_hash = encode(
           extensions.digest(v_rule.display_name || '|' || t.date::text || '|' ||
                  t.amount_cents::text || '|' || t.card_suffix, 'sha256'), 'hex'),
         kind = case
           when v_rule.fixed_kind is null then t.kind
           when v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense')
             and t.amount_cents <= 0 then t.kind
           when v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income')
             and t.amount_cents >= 0 then t.kind
           else v_rule.fixed_kind end,
         -- P2P method (Nov 30, 2026; clear direction Dec 3, 2026,
         -- M-N5): a rule with a real method stamps it; a rule with
         -- NO method (NULL) or 'not_p2p' CLEARS the stored marker
         -- (NULL) on matched rows, so "Not a P2P payment" on a rule
         -- actually un-tags the rows instead of leaving them in the
         -- P2P filter while the editor toasts "Saved." 'not_p2p'
         -- is a RULE-level marker only and must never land on a
         -- row: transactions_p2p_method_check forbids it, so
         -- stamping it raised 23514 and broke every merge / re-save
         -- of a rule carrying it (TOIREMORG / TOIREM, Dec 2, 2026).
         p2p_method = case
           when v_rule.p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app') then v_rule.p2p_method
           else null end
    from matched m
   where t.id = m.id
     and (t.merchant <> v_rule.display_name
       or (v_rule.fixed_kind is not null and t.kind <> v_rule.fixed_kind
           and not (v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense') and t.amount_cents <= 0)
           and not (v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income') and t.amount_cents >= 0))
       or (v_rule.p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app') and t.p2p_method is distinct from v_rule.p2p_method)
       or ((v_rule.p2p_method is null or v_rule.p2p_method = 'not_p2p') and t.p2p_method is not null));
  get diagnostics v_count = row_count;
  -- Expense record (Dec 1, 2026): a rule stamping kind='expense'
  -- also owns the single RecurringExpense for the merchant — ONE per
  -- (household, merchant name), never a duplicate. The oldest
  -- matching live expense row carries the record; later matching
  -- rows share it. Frequency comes from the rule, monthly when the
  -- rule carries none. Runs even when the UPDATE above touched
  -- nothing (rows already stamped expense still need the record).
  if v_rule.fixed_kind = 'expense' then
    insert into public.recurring_expenses (household_id, transaction_id, name, amount_cents, frequency)
    select v_rule.household_id, t.id, v_rule.display_name, t.amount_cents,
           coalesce(v_rule.expense_frequency, 'monthly')
      from public.transactions t
     where t.household_id = p_household_id
       and t.kind = 'expense'
       and t.amount_cents > 0
       and not coalesce(t.excluded, false)
       and (v_rule.scope_suffixes is null
            or coalesce(cardinality(v_rule.scope_suffixes), 0) = 0
            or btrim(t.card_suffix::text) = any(v_rule.scope_suffixes))
       and (public.merchant_rule_key(t.merchant) = v_rule.pattern_key
         or (v_rule.match_type = 'prefix'
             and starts_with(public.merchant_rule_key(t.merchant), v_rule.pattern_key))
         or (v_rule.match_type = 'includes'
             and strpos(public.merchant_rule_squash(t.merchant), v_rule.pattern_squash) > 0)
         or public.merchant_rule_squash(t.merchant) = v_rule.pattern_squash)
       and not exists (select 1 from public.recurring_expenses e
                        where e.household_id = v_rule.household_id
                          and e.name = v_rule.display_name)
     order by t.created_at asc
     limit 1
    on conflict (transaction_id) do nothing;
  end if;
  return v_count;
end;
$function$;

-- §2 merge_bank_email_pair: I-F4(a).
CREATE OR REPLACE FUNCTION public.merge_bank_email_pair(p_bank_id uuid, p_email_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- I-F4(a) (Dec 3, 2026): the merge proves the kept purchase is
  -- real (two records agree it happened), so a provisional kept
  -- row becomes verified instead of staying provisional forever
  -- (Croustille case, Nov 17, 2026: posted rows merged into
  -- provisional bank rows that then stayed provisional; no future
  -- sync event would ever touch them).
  update public.transactions set state = 'verified'
   where id = p_bank_id and state = 'provisional';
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
$function$;

-- §3 resolve_duplicate_candidate: I-F4(a).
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

-- §4 sweep_stale_provisional_transactions (NEW): I-F4(b).
CREATE OR REPLACE FUNCTION public.sweep_stale_provisional_transactions(p_household_id uuid DEFAULT NULL::uuid, p_days integer DEFAULT 30)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cutoff date := current_date - coalesce(p_days, 30);
  v_count integer := 0;
begin
  with swept as (
    update public.transactions t
       set excluded = true,
           state = 'reversed',
           pre_exclusion_state = 'provisional',
           exclude_reason = 'Stale provisional Plaid row auto-reversed: older than ' || coalesce(p_days, 30)::text || ' days with no posted match.'
     where t.source = 'plaid'
       and t.state = 'provisional'
       and coalesce(t.excluded, false) is not true
       and (p_household_id is null or t.household_id = p_household_id)
       and t.date < v_cutoff
       and not exists (
         select 1 from public.transactions m
          where m.household_id = t.household_id
            and m.id <> t.id
            and m.state = 'verified'
            and coalesce(m.excluded, false) is not true
            and m.amount_cents = t.amount_cents
            and public.merchant_rule_squash(m.merchant) = public.merchant_rule_squash(t.merchant)
            and abs(m.date - t.date) <= 7
       )
       and not exists (
         select 1 from public.transactions e
          where e.household_id = t.household_id
            and e.id <> t.id
            and e.source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
              'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert')
            and coalesce(e.excluded, false) is not true
            and e.amount_cents = t.amount_cents
            and public.merchant_rule_squash(e.merchant) = public.merchant_rule_squash(t.merchant)
            and abs(e.date - t.date) <= 2
       )
       and not exists (
         select 1 from public.duplicate_candidates c
          where c.status = 'pending'
            and (c.canonical_transaction_id = t.id or c.duplicate_transaction_id = t.id)
       )
       and not exists (
         -- B-1 (Dec 5, 2026): a merged candidate's canonical row is a
         -- decided purchase — two records agreed it happened, the
         -- same logic as the I-F4(a) flip in the merge paths. The
         -- staleness sweep must never auto-reverse it, even if a
         -- pre-Dec-3 merge never flipped it to verified (Croustille
         -- $7.90 / $19.28 Nov 17, MacKenzie-Childs $233.69 Dec 1:
         -- merged before the flip deployed, still provisional, the
         -- sweep would otherwise reverse them ~Dec 18 / ~Jan 1).
         -- Defence in depth alongside the backfill-flip: a future
         -- missed flip can never delete a decided purchase.
         select 1 from public.duplicate_candidates c
          where c.status = 'merged'
            and c.canonical_transaction_id = t.id
       )
       and not exists (
         select 1 from public.transactions r
          where r.original_purchase_id = t.id
            and coalesce(r.excluded, false) is not true
            and r.state not in ('excluded', 'reversed')
       )
     returning t.id, t.household_id, t.merchant, t.amount_cents, t.date
  )
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  select household_id, null, 'system (stale-provisional sweep)', 'Stale provisional row auto-reversed',
         'Provisional Plaid row ' || merchant || ' ' || amount_cents::text || ' cents dated ' || date::text
         || ' auto-reversed: older than ' || coalesce(p_days, 30)::text || ' days with no posted match.'
    from swept;
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;
revoke execute on function public.sweep_stale_provisional_transactions(uuid, integer) from public;
grant execute on function public.sweep_stale_provisional_transactions(uuid, integer) to service_role;

-- §5 decide_split_refund_review: R-P8.
CREATE OR REPLACE FUNCTION public.decide_split_refund_review(p_review_item_id uuid, p_destination text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_item public.split_refund_review_items%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_destination is null or p_destination not in ('spending', 'tzedaka') then
    raise exception 'invalid destination: % (expected spending or tzedaka)', coalesce(p_destination, '');
  end if;
  select * into v_item from public.split_refund_review_items where id = p_review_item_id for update;
  if not found then raise exception 'review item not found'; end if;
  if v_item.status <> 'pending' then raise exception 'review item is not pending'; end if;
  -- R-P8 (Dec 3, 2026): deciding a split refund is a money
  -- decision — admin-only, like the other money decisions
  -- (resolve_p2p_review_item, resolve_duplicate_candidate).
  -- Was member-gated only ("not a household member").
  if not exists (select 1 from public.household_members
                 where household_id = v_item.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  update public.split_refund_review_items
     set status = 'decided', decided_destination = p_destination, decided_at = now()
   where id = p_review_item_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (v_item.household_id, auth.uid(), 'admin', 'Split refund review decided',
            'Refund of ' || v_item.amount_cents::text || ' cents decided to come off '
            || p_destination || ' (review item ' || p_review_item_id::text || ').');
end;
$function$;

-- §6 resolve_p2p_review_item: R-P10.
CREATE OR REPLACE FUNCTION public.resolve_p2p_review_item(p_item_id uuid, p_method text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_item public.p2p_review_items%rowtype;
  v_tx public.transactions%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_method is null or p_method not in ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_method;
  end if;
  select * into v_item from public.p2p_review_items where id = p_item_id for update;
  if not found then raise exception 'review item not found'; end if;
  if v_item.status <> 'pending' then raise exception 'review item already resolved'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_item.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select * into v_tx from public.transactions where id = v_item.transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  -- R-P10 (Dec 3, 2026): the transaction must belong to the
  -- caller's household. The def previously fetched it by id only,
  -- so a crafted item id could stamp a row in another household
  -- (and teach a rule there).
  if v_tx.household_id <> v_item.household_id then
    raise exception 'transaction belongs to another household';
  end if;
  -- Teach the rule (pattern = the merchant as stored; exact match;
  -- display name unchanged). A later answer for the same merchant
  -- overwrites the method; other rule fields (fixed kind, rename)
  -- are preserved by the ON CONFLICT update.
  insert into public.merchant_rules
    (household_id, pattern_text, pattern_key, pattern_squash, match_type,
     display_name, fixed_kind, p2p_method, created_by)
  values
    (v_item.household_id, v_tx.merchant,
     public.merchant_rule_key(v_tx.merchant),
     public.merchant_rule_squash(v_tx.merchant),
     'exact', v_tx.merchant, null, p_method, auth.uid())
  on conflict (household_id, pattern_key, match_type)
  do update set p2p_method = excluded.p2p_method, updated_at = now();
  -- Stamp this row when the answer is a real method. 'not_p2p'
  -- leaves the stored marker alone (null).
  if p_method <> 'not_p2p' then
    update public.transactions set p2p_method = p_method where id = v_tx.id;
  end if;
  update public.p2p_review_items
     set status = 'resolved', resolved_method = p_method,
         resolved_by = auth.uid(), resolved_at = now()
   where id = p_item_id;
end;
$function$;

-- §7 create_household: A-N3.
-- NOTE: removing the parameter default requires DROP first
-- (CREATE OR REPLACE cannot remove defaults, 42P13).
drop function if exists public.create_household(text);
CREATE OR REPLACE FUNCTION public.create_household(p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  new_id uuid;
  v_name text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if exists (select 1 from household_members where user_id = auth.uid()) then
    raise exception 'already in a household';
  end if;
  -- A-N3 (Dec 3, 2026): household name REQUIRED, no default
  -- fallback (standing rule). Was: empty/blank defaulted to
  -- 'Household' server-side; the client was the only enforcement,
  -- so any direct API caller could create an unnamed household.
  if p_name is null or btrim(p_name) = '' then
    raise exception 'household name is required';
  end if;
  v_name := left(trim(p_name), 80);
  insert into households (name, base_allowance_cents, invite_code, owner_id)
    values (v_name, 37500, generate_invite_code(), auth.uid())
    returning id into new_id;
  insert into household_members (household_id, user_id, role)
    values (new_id, auth.uid(), 'admin');
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (new_id, auth.uid(), 'admin', 'Household created',
            'Created via create_household RPC; creator is admin and owner.');
  return new_id;
end;
$function$;
revoke execute on function public.create_household(text) from public;
grant execute on function public.create_household(text) to authenticated;

-- §8 remove_household_member: A-P27.
CREATE OR REPLACE FUNCTION public.remove_household_member(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_household_id uuid;
  v_owner_id uuid;
  v_name text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if p_user_id is null then
    raise exception 'member is required';
  end if;
  select hm.household_id into v_household_id
    from household_members hm where hm.user_id = auth.uid();
  if v_household_id is null then
    raise exception 'not in a household';
  end if;
  select h.owner_id into v_owner_id
    from households h where h.id = v_household_id;
  if v_owner_id is null or v_owner_id <> auth.uid() then
    raise exception 'owner only';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'you cannot remove yourself';
  end if;
  if not exists (
    select 1 from household_members hm
     where hm.household_id = v_household_id and hm.user_id = p_user_id
  ) then
    raise exception 'that person is not a member of your household';
  end if;
  select coalesce(nullif(btrim(hm.display_name), ''),
                  split_part(u.email, '@', 1))
    into v_name
    from household_members hm
    join auth.users u on u.id = hm.user_id
   where hm.household_id = v_household_id and hm.user_id = p_user_id;
  delete from household_members
   where household_id = v_household_id and user_id = p_user_id;
  -- A-P27 (Dec 3, 2026): the removed member's push tokens die with
  -- their membership, so a removed member can never be pushed again
  -- (and a re-added member re-registers cleanly).
  delete from public.push_tokens where user_id = p_user_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_household_id, auth.uid(), 'admin', 'Member removed',
            'Removed ' || coalesce(v_name, 'a member')
            || ' from the household. They can no longer see the household.');
end;
$function$;

-- §9 I-F6: plain NON-UNIQUE dedupe_hash index (dedupe-fix.sql
-- already declares it; it was never applied live). Deliberately NOT
-- unique: the unique constraint was removed because it blocked real
-- repeat purchases and lost data. Hash lookups in plaid-sync steps
-- 3/3c/3d and gmail-poll are sequential scans without it.
create index if not exists transactions_household_dedupe_hash_idx
  on transactions (household_id, dedupe_hash);

-- §10 M-P14: delete the bad cached lookup row (MORTGAGE ->
-- mortgagecalculator.org, status 'found', looked_up_at
-- 2026-12-02 00:14:16). The gate in resolve-merchant-domain now
-- accepts merchant-contains-domain only, so a fresh lookup cannot
-- re-find it.
delete from public.merchant_domain_lookups where merchant_key = 'MORTGAGE';
