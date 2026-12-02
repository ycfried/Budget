-- Merchant-rule re-apply: old-display matching (Dec 2, 2026).
--
-- THE BUG (proven by the Dec 2 push audit in PH2 and live, read-only):
-- the merchant-editor P2P follow-up (server PR #139 + app PR #142)
-- makes the follow-up update use the rule id the rename RPC
-- returned, so the RULE gets p2p_method — but the method never lands
-- on already-renamed rows. Root cause: apply_merchant_rule_to_rows
-- matches rows only by bank-name key/squash (key(t.merchant) =
-- pattern_key or squash-equal). Once rename_transaction_and_apply_rule
-- renames a row to the display name, the row no longer matches its
-- own rule, so the follow-up update's re-apply is a no-op for it.
-- The same hole means a re-rename's new display name and a changed
-- fixed_kind never propagate to already-renamed rows.
--   PH2: after rename + follow-up + second save, the row still wore
--   the old display name (AUDIT MERCHANT 1, rule says AUDIT MERCHANT
--   UNO) with p2p_method NULL.
--   Live (read-only): the CLEANING LADY row ea713f57 (Nov 26, plaid)
--   has p2p_method NULL; 0 live CLEANING LADY rows carry 'zelle'
--   even though rule 1c4cb9b1 (ELBA MORALES SOLANO -> CLEANING LADY)
--   does. The app reads the row's stored marker for the brand icon,
--   so the Elba row still shows no Zelle tile.
--
-- THE FIX — OLD-DISPLAY MATCHING (coordinator-authorized):
-- apply_merchant_rule_to_rows gains a 3-arg overload carrying the
-- rule's PRE-UPDATE display name, and also re-applies rows wearing
-- the name THIS rule previously gave them. It does NOT match on the
-- CURRENT display name: that would cross-stamp when another rule's
-- pattern equals this rule's display name (a row under that other
-- rule still wears its bank name, which equals this rule's display).
-- The pre-update name is passed by exactly the two callers that
-- change a rule's display name:
--   * update_merchant_rule 5-arg base — v_rule.display_name, read
--     FOR UPDATE before the update;
--   * rename_transaction_and_apply_rule — the rule's display name
--     before the upsert (NULL when the rule is new).
-- All other callers keep the 2-arg call, which delegates with NULL
-- (unchanged behaviour).
--
-- SECOND DEFECT FOUND WHILE FIXING (same hole, same call chain):
-- the 6-arg update_merchant_rule sets p2p_method AFTER delegating
-- to the 5-arg base, so the base's re-apply runs while the rule
-- still carries the OLD method — even bank-name rows never got the
-- new method from an update. The 7/8/9-arg overloads already set
-- their field FIRST (scope / icon_domain / expense_frequency) and
-- then delegate; the 6-arg now does the same for p2p_method.
-- With that ordering, one re-apply in the 5-arg base sees every new
-- field value (p2p_method, scope, icon_domain, expense_frequency,
-- display name, fixed_kind, pattern) at once.
--
-- SCOPE: only the four functions below change, copied from the LIVE
-- definitions (pg_get_functiondef, Dec 2, 2026) with ONLY the fix.
-- The repo's counts-as-expense-rules.sql §3c rename body is STALE
-- (returns integer; live returns jsonb with rule_id) — do NOT
-- re-apply that file as-is or the app's follow-up (which needs the
-- rule id) breaks. The expense-record step inside apply is
-- deliberately untouched: it runs AFTER the UPDATE, when rows wear
-- the NEW display name, so old-display matching cannot anchor it,
-- and matching the current display there carries the same
-- cross-stamp risk this fix rejects. That pre-existing gap (a
-- rule stamped kind='expense' owns its RecurringExpense only via
-- rows still wearing the bank name) is unchanged by this fix.
--
-- Idempotent: CREATE OR REPLACE throughout; safe to re-run.
-- Apply via the supabase_sql helper or the dashboard SQL editor.
-- Verify in PH2 (see the PR description for cases a–f), then merge.

-- §1. apply_merchant_rule_to_rows — 3-arg overload + 2-arg wrapper.
-- The 2-arg keeps its signature and grants (service_role only);
-- it delegates to the 3-arg with NULL old display, so every
-- existing caller is behaviour-identical. The 3-arg adds ONE
-- OR branch to the matched CTE: key(t.merchant) =
-- key(p_old_display_name). Key-equal only — NOT squash-equal:
-- "wearing the name" means the stored merchant IS the old display
-- (rename stores the key form verbatim); squash would widen the
-- match to bank spellings that merely collapse to the display.
-- The scope filter still gates the old-display branch (it is an
-- AND outside the OR group), so narrowing a scope still does not
-- un-rename rows on other cards — same contract as before.
-- The UPDATE's WHERE clause is unchanged: a matched row is only
-- written when its merchant, kind, or p2p_method actually differs,
-- so a second save of identical values is a no-op (no duplicate
-- rules, no churn).
create or replace function public.apply_merchant_rule_to_rows(
  p_household_id uuid, p_rule_id uuid, p_old_display_name text)
returns integer
language plpgsql
security definer
set search_path = public
as $$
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
         -- P2P method (Nov 30, 2026): a rule with a method stamps it;
         -- a rule without one leaves the stored value alone, so a
         -- hand-set marker is never blanked by a rename.
         p2p_method = coalesce(v_rule.p2p_method, t.p2p_method)
    from matched m
   where t.id = m.id
     and (t.merchant <> v_rule.display_name
       or (v_rule.fixed_kind is not null and t.kind <> v_rule.fixed_kind
           and not (v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense') and t.amount_cents <= 0)
           and not (v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income') and t.amount_cents >= 0))
       or (v_rule.p2p_method is not null and t.p2p_method is distinct from v_rule.p2p_method));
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
$$;
revoke execute on function public.apply_merchant_rule_to_rows(uuid, uuid, text) from public;
revoke execute on function public.apply_merchant_rule_to_rows(uuid, uuid, text) from authenticated;
revoke execute on function public.apply_merchant_rule_to_rows(uuid, uuid, text) from anon;
grant execute on function public.apply_merchant_rule_to_rows(uuid, uuid, text) to service_role;

create or replace function public.apply_merchant_rule_to_rows(
  p_household_id uuid, p_rule_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
begin
  return public.apply_merchant_rule_to_rows(p_household_id, p_rule_id, null);
end;
$$;
-- CREATE OR REPLACE preserves the 2-arg grants (service_role only).

-- §2. update_merchant_rule 5-arg base — pass the PRE-UPDATE display
-- name to the re-apply. v_rule was read FOR UPDATE before the
-- update, so v_rule.display_name is the name this rule previously
-- gave its renamed rows. Live body + this one call change only.
create or replace function public.update_merchant_rule(p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text, p_pattern text default null::text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_rule public.merchant_rules%rowtype;
  v_display text;
  v_key text;
  v_new_key text;
  v_new_match text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_rule from public.merchant_rules where id = p_rule_id for update;
  if not found then raise exception 'merchant rule not found'; end if;
  if p_display_name is not null then
    v_display := public.merchant_rule_key(p_display_name);
    if v_display = '' then raise exception 'display name must not be empty'; end if;
  end if;
  if p_fixed_kind is not null and p_fixed_kind not in
    ('charge', 'refund', 'fund_charge', 'payment', 'cashback', 'charity', 'transfer', 'income', 'expense') then
    raise exception 'invalid fixed kind: %', p_fixed_kind;
  end if;
  if p_match_type is not null and p_match_type not in ('exact', 'includes') then
    raise exception 'match_type must be exact or includes';
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_rule.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- A blank pattern keeps the existing one (the client sends null
  -- for it, but a blank string must not save a blank pattern).
  if p_pattern is not null then
    v_key := public.merchant_rule_key(p_pattern);
    if v_key = '' then v_key := null; end if;
  end if;
  v_new_key := coalesce(v_key, v_rule.pattern_key);
  v_new_match := coalesce(p_match_type, v_rule.match_type);
  if (v_new_key, v_new_match) <> (v_rule.pattern_key, v_rule.match_type) then
    if exists (select 1 from public.merchant_rules
                where household_id = v_rule.household_id
                  and id <> p_rule_id
                  and pattern_key = v_new_key
                  and match_type = v_new_match) then
      raise exception 'a rule with that pattern already exists';
    end if;
  end if;
  update public.merchant_rules
     set display_name = coalesce(v_display, display_name),
         fixed_kind = p_fixed_kind,
         match_type = coalesce(p_match_type, match_type),
         pattern_text = case when v_key is not null then btrim(p_pattern) else pattern_text end,
         pattern_key = case when v_key is not null then v_key else pattern_key end,
         pattern_squash = case when v_key is not null then public.merchant_rule_squash(p_pattern) else pattern_squash end,
         updated_at = now()
   where id = p_rule_id;
  -- Re-apply the rule to matching rows, the same re-apply the
  -- rename path does — a changed pattern renames the rows it now
  -- matches, and a changed display name / match type takes effect
  -- on old rows too. The re-apply also carries the rule's
  -- PRE-UPDATE display name, so rows this rule previously renamed
  -- (which wear the old display, not the bank name) are re-applied
  -- too — p2p_method, fixed_kind and the new display name all land
  -- on them. This is also what makes merge re-pointing propagate:
  -- re-pointing a rule at the surviving display name is a 5-arg
  -- update, and the loser's already-renamed rows wear the loser's
  -- old display name, which is passed here.
  perform public.apply_merchant_rule_to_rows(v_rule.household_id, p_rule_id, v_rule.display_name);
end;
$function$;

-- §3. update_merchant_rule 6-arg — set p2p_method FIRST, then
-- delegate, so the 5-arg base's re-apply already sees the new
-- method. (Before: delegate first, set after, no second re-apply —
-- the new method never reached ANY existing row.) Validation first;
-- the whole call is one transaction, so a delegation failure rolls
-- the method change back with it. Live body + this reordering only.
create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_p2p_method is not null and p_p2p_method not in
    ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_p2p_method;
  end if;
  update public.merchant_rules
     set p2p_method = p_p2p_method, updated_at = now()
   where id = p_rule_id;
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern);
end;
$$;
revoke execute on function public.update_merchant_rule(uuid, text, text, text, text, text) from public;
grant execute on function public.update_merchant_rule(uuid, text, text, text, text, text) to authenticated;

-- §4. rename_transaction_and_apply_rule — pass the rule's display
-- name BEFORE the upsert to the re-apply. When the rename teaches
-- a NEW rule there is no old display (NULL); when it re-teaches an
-- existing rule (re-rename), the rows already wearing the old
-- display are re-applied to the new one. Live body (jsonb return
-- with rule_id, PR #139) + this capture only.
create or replace function public.rename_transaction_and_apply_rule(p_transaction_id uuid, p_display_name text, p_fixed_kind text, p_match_type text default 'exact'::text, p_pattern text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_txn public.transactions%rowtype;
  v_rule_id uuid;
  v_count integer := 0;
  v_display text := public.merchant_rule_key(p_display_name);
  v_pattern text;
  v_old_display text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if v_display = '' then raise exception 'display name must not be empty'; end if;
  if p_match_type is null or p_match_type not in ('exact', 'includes') then
    raise exception 'match_type must be exact or includes';
  end if;
  if p_fixed_kind is not null and p_fixed_kind not in
    ('charge', 'refund', 'fund_charge', 'payment', 'cashback', 'charity', 'transfer', 'income', 'expense') then
    raise exception 'invalid fixed kind: %', p_fixed_kind;
  end if;
  select * into v_txn from public.transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_txn.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  perform 1 from public.households where id = v_txn.household_id for update;
  -- The match value (build 74): the owner's edited words for an
  -- 'includes' rule, else the transaction's own bank name.
  -- source_merchant stays the bank name, for reference.
  v_pattern := case when p_match_type = 'includes'
    then coalesce(nullif(btrim(p_pattern), ''), v_txn.merchant)
    else v_txn.merchant end;
  -- The rule's display name BEFORE this rename, for the old-display
  -- re-apply below. NULL when the rule is new (nothing wears an old
  -- display yet). Read before the upsert overwrites it.
  select display_name into v_old_display from public.merchant_rules
   where household_id = v_txn.household_id
     and pattern_key = public.merchant_rule_key(v_pattern)
     and match_type = p_match_type;
  -- Teach (or reuse) the rule for this transaction's spelling.
  insert into public.merchant_rules
    (household_id, pattern_text, pattern_key, pattern_squash, source_merchant, match_type,
     display_name, fixed_kind, created_by)
  values (v_txn.household_id, v_pattern,
          public.merchant_rule_key(v_pattern),
          public.merchant_rule_squash(v_pattern),
          v_txn.merchant,
          p_match_type, v_display, p_fixed_kind, auth.uid())
  on conflict (household_id, pattern_key, match_type) do update
    set display_name = excluded.display_name,
        fixed_kind = excluded.fixed_kind,
        updated_at = now()
  returning id into v_rule_id;
  -- Apply it to every matching row, old included — including rows
  -- wearing the rule's previous display name (v_old_display).
  v_count := public.apply_merchant_rule_to_rows(v_txn.household_id, v_rule_id, v_old_display);
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_txn.household_id, auth.uid(), 'admin', 'Merchant renamed',
          'Renamed "' || v_txn.merchant || '" to "' || v_display || '"'
          || case when p_fixed_kind is null then '' else ' (kind ' || p_fixed_kind || ')' end
          || case when v_pattern <> v_txn.merchant then ' (matches "' || v_pattern || '")' else '' end
          || ' — ' || v_count::text || ' row(s) updated, rule applies to new rows too.');
  return jsonb_build_object('renamed_count', v_count, 'rule_id', v_rule_id);
end;
$function$;
