-- all-banks-expense-aware-merge.sql — auto-merge beyond Amex + expense-aware merge (Dec 1, 2026).
--
-- OWNER DECISIONS (Dec 1, 2026 — "Yes..", with the condition that it
-- "must work together with the expense rules and sheets everywhere
-- people should recognize it"):
--   (1) The SQL auto-merge extends beyond Amex to ALL ten EMAIL_SOURCES
--       banks (canonical.ts EMAIL_SOURCES). Same eligibility as before.
--   (2) An expense-tagged email row and its bank charge row are the
--       SAME purchase and must still fold: the expense case is the ONLY
--       cross-kind merge allowed — kind-equality safety stays for every
--       other kind. The kept row keeps kind='expense' + the single
--       RecurringExpense link (re-pointed, never duplicated); see the
--       carry in supabase/merge-carry-state.sql.
--
-- CHARITY-AWARE EXTENSION (Dec 2, 2026 — owner: "These should be auto
-- merge?"): a bank row the owner marked as a charity gift
-- (mark_transaction_charity) and its plain charge email alert are the
-- SAME purchase and must still fold — the kind difference is the
-- marking, not a different purchase. So the cross-kind allowance
-- grows from {charge, expense} to {charge, expense, charity} in the
-- check (§1) and in the two try_auto_merge candidate predicates
-- (§2, §4); the carry (merge-carry-state.sql) carries kind='charity'
-- from a folded row onto a charge kept row, mirroring expense.
-- Live case: AMAZON $33.79 Dec 2, bank marked charity Dec 2 18:01,
-- email charge — flagged 'lookalike' instead of merging, because the
-- kind check refused before relatedness (confirmed alias + substring)
-- was ever consulted. The Dec 1 note in merge-carry-state.sql that a
-- charity reclassification "correctly refuses" is superseded by this
-- owner decision for the unambiguous 1-to-1 case. Every other kind
-- mismatch still refuses. Ambiguity guard (§3): a candidate whose
-- bank or email row also appears in ANOTHER pending candidate (one
-- email matching two identical bank rows, or vice versa) is skipped —
-- both pairings stay pending for a human, never auto-merged.
--
-- WHAT WAS GATED WHERE (verified live, Dec 1, 2026):
--   * The TS path was ALREADY all-banks: canonical.ts autoMergeEligible
--     checks isEmailSource(emailRow.source) (all 10 banks), and
--     plaid-sync's hash claim + gmail-poll/ingest-amex-alert bank-first
--     guard use it. Only the SQL path was Amex-gated:
--       bank_email_merge_check: v_email.source <> 'amex_alert'
--       try_auto_merge_bank_email: e.source = 'amex_alert' (3 places)
--       auto_merge_pending_bank_email_duplicates: source = 'amex_alert'
--     This file fixes exactly those gates. The TS bank-first guard
--     (findCoveringBankRow) DELIBERATELY keeps kind-equality: if it
--     swallowed a rule-tagged expense alert against a charge bank row,
--     the purchase would stay kind='charge' and the expense tag would
--     be lost. Instead the alert inserts, and the SQL merge below
--     folds it with the expense carried onto the kept row (gmail-poll's
--     end-of-poll sweep heals a missed pair within one poll cycle).
--   * The merge itself (merge_bank_email_pair) needs no change: it
--     already calls carry_merge_state before excluding the email row,
--     and the expense carry lives there (merge-carry-state.sql).
--     APPLY merge-carry-state.sql as well if it is not already live —
--     this file does not redefine carry_merge_state.
--
-- FUNCTIONS BELOW are copied from the LIVE definitions
-- (pg_get_functiondef, Dec 1, 2026) with ONLY the changes noted.
-- Do NOT re-apply supabase/auto-merge-bank-email.sql or
-- supabase/dedupe-review-queue.sql as-is (stale — they predate
-- PR #128 and their merge functions lack the carry + refund-link
-- guard). CREATE OR REPLACE preserves live grants.
--
-- APPLY: via the supabase_sql helper (one file, idempotent).
--
-- §0. transactions.source CHECK — the blocker under the blocker --------
-- (Found by testing, Dec 1, 2026): the live transactions_source_check
-- allowed only csv / amex_alert / chase_alert / plaid / manual /
-- restored — so the other eight EMAIL_SOURCES banks could not even
-- be STORED (gmail-poll's insert would fail the CHECK), let alone
-- auto-merged. Live data confirms it: only amex_alert rows exist
-- (94) plus plaid/manual. Widening a CHECK to admit more values is
-- safe for existing data (no stored row violates the wider set).
-- Without this, §1–§3 below would be dead code for eight banks.
alter table public.transactions
  drop constraint if exists transactions_source_check;
alter table public.transactions
  add constraint transactions_source_check
  check (source in ('csv', 'amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
    'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert',
    'plaid', 'manual', 'restored'));

-- §1. bank_email_merge_check — all email sources + expense cross-kind --
create or replace function public.bank_email_merge_check(
  p_bank_id uuid, p_email_id uuid, p_allow_excluded_bank boolean)
returns text
language plpgsql
stable
set search_path = public
as $$
declare
  v_bank public.transactions%rowtype;
  v_email public.transactions%rowtype;
begin
  select * into v_bank from public.transactions where id = p_bank_id;
  if not found then return 'bank row not found'; end if;
  select * into v_email from public.transactions where id = p_email_id;
  if not found then return 'email row not found'; end if;
  if v_bank.source <> 'plaid' then return 'bank row is not plaid'; end if;
  -- All-banks (Dec 1, 2026): was `v_email.source <> 'amex_alert'`.
  -- The ten sources are canonical.ts EMAIL_SOURCES; a new bank means
  -- adding its source here AND there (and a parser in gmail-parse.ts).
  if v_email.source not in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
      'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert') then
    return 'email row is not an email alert source';
  end if;
  if v_bank.household_id <> v_email.household_id then return 'different households'; end if;
  if v_bank.amount_cents <> v_email.amount_cents then return 'amount differs'; end if;
  -- Expense-aware (Dec 1, 2026) + charity-aware (Dec 2, 2026):
  -- kinds must match, EXCEPT the cross-kind cases inside the
  -- money-out family {charge, expense, charity} — a charge and an
  -- expense, or a charge and a charity-marked row, for the same
  -- purchase (rule- or manually-tagged email row + its bank charge
  -- row, or the mirror: rule-stamped / charity-marked bank row + a
  -- plain charge alert). Every other kind mismatch still refuses,
  -- as before.
  if v_bank.kind <> v_email.kind
     and not (v_bank.kind in ('charge', 'expense', 'charity') and v_email.kind in ('charge', 'expense', 'charity')) then
    return 'kind differs';
  end if;
  if abs(v_bank.date - v_email.date) > 2 then return 'dates more than 2 days apart'; end if;
  if v_bank.card_suffix <> v_email.card_suffix
     and v_bank.card_suffix <> '0000' and v_email.card_suffix <> '0000' then
    return 'card suffix differs';
  end if;
  -- Safeguard (2): TOIREMORG never merges, any spelling.
  if position('TOIREMORG' in public.merchant_rule_key(v_bank.merchant)) > 0
     or position('TOIREMORG' in public.merchant_rule_key(v_email.merchant)) > 0 then
    return 'toiremorg pair never auto-merges';
  end if;
  -- Safeguard (1): any prior candidate row blocks auto-merge.
  if exists (select 1 from public.duplicate_candidates c
              where (c.canonical_transaction_id = p_bank_id and c.duplicate_transaction_id = p_email_id)
                 or (c.canonical_transaction_id = p_email_id and c.duplicate_transaction_id = p_bank_id)) then
    return 'pair already resolved';
  end if;
  if not p_allow_excluded_bank
     and (v_bank.excluded or v_bank.state = 'excluded') then
    return 'bank row excluded';
  end if;
  if v_email.excluded or v_email.state = 'excluded' then return 'email row excluded'; end if;
  if not public.merchants_related_for_merge(v_bank.household_id, v_bank.merchant, v_email.merchant,
      btrim(v_bank.card_suffix::text), btrim(v_email.card_suffix::text)) then
    return 'merchants not related';
  end if;
  return 'ok';
end;
$$;

-- §2. try_auto_merge_bank_email — all email sources + expense cross-kind
-- Live body; the three candidate queries change `e.source =
-- 'amex_alert'` to the ten-source list and `e.kind = v_bank.kind`
-- to the expense-aware kind predicate. bank_email_merge_check is
-- the final arbiter in every query, so the predicate here only
-- widens the candidate set to what the check can pass.
create or replace function public.try_auto_merge_bank_email(p_bank_txn_id uuid)
 returns text
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_bank public.transactions%rowtype;
  v_match record;
  v_count integer;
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
  if v_count = 0 then return 'no-match'; end if;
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

-- §3. auto_merge_pending_bank_email_duplicates — all email sources ------
-- Live body; the single change is the email-row identification:
-- `source = 'amex_alert'` becomes the ten-source list. The
-- eligibility itself runs through bank_email_merge_check (§1), so
-- the expense cross-kind case merges here too — and, since Dec 2,
-- 2026, the charity cross-kind case as well. Plus the ambiguity
-- guard below it: a candidate sharing a row with another pending
-- candidate is skipped, never merged.
create or replace function public.auto_merge_pending_bank_email_duplicates(p_household_id uuid)
 returns table (candidate_id uuid, outcome text, kept_bank_row_id uuid)
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_cand record;
  v_bank_id uuid;
  v_email_id uuid;
  v_check text;
  v_bank public.transactions%rowtype;
begin
  for v_cand in
    select * from public.duplicate_candidates
     where household_id = p_household_id and status = 'pending'
     order by created_at asc
  loop
    -- Identify the bank row and the email row regardless of which
    -- side the candidate recorded as canonical.
    select id into v_bank_id from public.transactions
     where id in (v_cand.canonical_transaction_id, v_cand.duplicate_transaction_id)
       and source = 'plaid' limit 1;
    select id into v_email_id from public.transactions
     where id in (v_cand.canonical_transaction_id, v_cand.duplicate_transaction_id)
       and source in ('amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert',
            'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert') limit 1;
    if v_bank_id is null or v_email_id is null then
      candidate_id := v_cand.id;
      outcome := 'skipped: not a Bank+Email pair';
      kept_bank_row_id := null;
      return next;
      continue;
    end if;
    -- Safeguard (1) for the pair itself is the candidate's own
    -- pending status; but a DIFFERENT candidate row may already
    -- link this pair (merged/separate) — bank_email_merge_check
    -- catches that, because this pending row is itself a candidate
    -- row for the pair. So the check below runs with the pending
    -- row temporarily invisible: delete-then-check would lose the
    -- row, so instead check everything EXCEPT the prior-candidate
    -- rule here, and let the check function handle the rest.
    -- Practical approach: run the full check, but treat ONLY the
    -- 'pair already resolved' refusal as ignorable when the only
    -- candidate rows for the pair are this pending one.
    v_check := public.bank_email_merge_check(v_bank_id, v_email_id, true);
    if v_check = 'pair already resolved' then
      if not exists (select 1 from public.duplicate_candidates c
                      where c.id <> v_cand.id
                        and ((c.canonical_transaction_id = v_bank_id and c.duplicate_transaction_id = v_email_id)
                             or (c.canonical_transaction_id = v_email_id and c.duplicate_transaction_id = v_bank_id))) then
        v_check := 'ok';
      end if;
    end if;
    if v_check <> 'ok' then
      candidate_id := v_cand.id;
      outcome := 'skipped: ' || v_check;
      kept_bank_row_id := null;
      return next;
      continue;
    end if;
    -- Ambiguity (Dec 2, 2026 — hard limit): when one email row
    -- matches two identical bank rows (or one bank row matches two
    -- email rows), BOTH pairings stay pending for a human. The queue
    -- must not merge the first pairing it visits and orphan the
    -- second — merging one would silently pick which row the email
    -- belongs to. So a candidate is skipped when either of its rows
    -- also appears in ANOTHER pending candidate with a different
    -- partner row. (The same pair recorded twice in opposite order
    -- does not count: the partner must differ.)
    if exists (select 1 from public.duplicate_candidates c2
                where c2.id <> v_cand.id
                  and c2.status = 'pending'
                  and ((c2.canonical_transaction_id = v_email_id and c2.duplicate_transaction_id <> v_bank_id)
                       or (c2.duplicate_transaction_id = v_email_id and c2.canonical_transaction_id <> v_bank_id)
                       or (c2.canonical_transaction_id = v_bank_id and c2.duplicate_transaction_id <> v_email_id)
                       or (c2.duplicate_transaction_id = v_bank_id and c2.canonical_transaction_id <> v_email_id))) then
      candidate_id := v_cand.id;
      outcome := 'skipped: ambiguous — row also in another pending pair';
      kept_bank_row_id := null;
      return next;
      continue;
    end if;
    -- Guard the un-exclude: if ANOTHER merged candidate already
    -- lists this bank row as its duplicate, the bank row was
    -- excluded as a duplicate of a third row — un-excluding it
    -- would resurrect a double-count. Refuse instead.
    if exists (select 1 from public.duplicate_candidates c
                where c.status = 'merged'
                  and c.duplicate_transaction_id = v_bank_id) then
      candidate_id := v_cand.id;
      outcome := 'skipped: bank row already merged away elsewhere';
      kept_bank_row_id := null;
      return next;
      continue;
    end if;
    -- Merge, then retire THIS pending candidate row: the merge
    -- itself inserts a 'merged' candidate for the pair, and the
    -- unique pair constraint forbids a second one — so delete the
    -- pending row first (it is superseded by the merged record).
    delete from public.duplicate_candidates where id = v_cand.id;
    perform public.merge_bank_email_pair(v_bank_id, v_email_id, 'auto-merge-pending-queue');
    candidate_id := v_cand.id;
    outcome := 'merged';
    kept_bank_row_id := v_bank_id;
    return next;
  end loop;
end;
$function$;

-- §4. try_auto_merge_email_row — NEW: merge from the email side --------
-- Mirror of try_auto_merge_bank_email, starting from an email row:
-- finds the one check-passing Plaid row (same household/amount,
-- dates within 2 days, expense-aware kind rule) and folds the email
-- row into it, or flags ambiguity for a human. This is the trigger
-- for a MANUALLY expense-tagged email row: tag_transaction_expense
-- calls it best-effort right after the tag (the bank row already
-- existed, so the bank-side try_auto_merge — which runs at Plaid
-- ingest — would never re-run). Same guards as the bank side:
-- TOIREMORG, prior-candidate, and ambiguity all refuse.
create or replace function public.try_auto_merge_email_row(p_email_txn_id uuid)
 returns text
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_email public.transactions%rowtype;
  v_match record;
  v_count integer;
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
  if v_count = 0 then return 'no-match'; end if;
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
