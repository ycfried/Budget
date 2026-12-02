-- counts-as-expense-rules.sql — "Counts as" + expense rules, server side (Dec 1, 2026).
--
-- OWNER DECISIONS (Dec 1, 2026):
--   * Labelling a row an expense requires a frequency up front — one-time,
--     weekly, monthly, yearly (quarterly already existed) — no silent
--     monthly default. One-time is a NEW frequency value: 'one_time'.
--   * A merchant rule can stamp kind='expense' (Counts as -> Expense):
--     merchant_rules gains expense_frequency, and create/update_merchant_rule
--     gain 9-arg overloads carrying p_expense_frequency (9th arg, after
--     p_icon_domain). The app passes the picked frequency when
--     fixed_kind='expense', else null.
--   * A rule-stamped expense also owns ONE RecurringExpense per
--     (household, merchant name) — never a duplicate — created by
--     apply_merchant_rule_to_rows and by the ingest path (see
--     ensure_rule_expense_for_transaction, §6), frequency from the
--     rule, monthly when the rule carries none.
--
-- DRIFT NOTES (read before re-applying anything else):
--   * tag_transaction_expense / create_recurring_expense /
--     update_recurring_expense have NO repo home — the bodies below are
--     copied from the LIVE definitions (pg_get_functiondef, Dec 1, 2026)
--     with ONLY the 'one_time' addition (+ the merge attempt in §1d).
--     This file is now their live home.
--   * create/update_merchant_rule 5-arg base bodies below are likewise
--     copied from LIVE with ONLY 'expense' added to the fixed-kind
--     validation list. The repo's supabase/merchant-rules.sql is STALE
--     here: its validation lists AND its fixed_kind CHECK both omit
--     'expense', while the LIVE table CHECK already allows 'expense'
--     (verified Dec 1, 2026) — the RPC validation was the actual
--     blocker: an expense rule could not be created at all. Do NOT
--     re-apply merchant-rules.sql as-is.
--   * rename_transaction_and_apply_rule (the merchant-editor teach path)
--     has the same stale validation list live — 'expense' added (§3c),
--     so teaching Counts-as -> Expense from the editor does not
--     hard-fail. It takes no frequency (frequency rides on the rule
--     via the 9-arg update, or backstops monthly).
--   * apply_merchant_rule_to_rows below is the LIVE body (from
--     merchant-rule-scope.sql, which matches live) with ONLY the
--     'expense' money-out guard additions + the expense-record step.
--
-- APPLY: via the supabase_sql helper (one file, idempotent
-- CREATE OR REPLACE / IF NOT EXISTS throughout).

-- §1. ONE-TIME FREQUENCY -------------------------------------------------
-- 1a. The table CHECK: 'one_time' joins the allowed frequencies.
alter table public.recurring_expenses
  drop constraint if exists recurring_expenses_frequency_check;
alter table public.recurring_expenses
  add constraint recurring_expenses_frequency_check
  check (frequency in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time'));

-- 1b. tag_transaction_expense — live body + 'one_time' + the
-- expense-aware merge attempt (§1d, inside the same function).
create or replace function public.tag_transaction_expense(p_transaction_id uuid, p_frequency text, p_reason text)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_row transactions%rowtype;
  v_now date;
  v_cur_week date;
  v_tx_week date;
  v_expense_id uuid;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_frequency is null or p_frequency not in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time') then
    raise exception 'invalid frequency: must be weekly, monthly, quarterly, yearly, or one_time';
  end if;
  select * into v_row from transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_row.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only'; end if;
  if v_row.excluded then raise exception 'transaction is in the Trash'; end if;
  if v_row.state = 'reversed' then raise exception 'transaction is reversed'; end if;
  if v_row.amount_cents <= 0 then raise exception 'only a money-out transaction can be an expense'; end if;
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  v_tx_week := v_row.date - extract(dow from v_row.date)::int;
  if v_cur_week > v_tx_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  update transactions set kind = 'expense',
    original_purchase_id = null
    where id = p_transaction_id;
  insert into public.recurring_expenses (household_id, transaction_id, name, amount_cents, frequency)
    values (v_row.household_id, p_transaction_id, v_row.merchant, v_row.amount_cents, p_frequency)
    on conflict (transaction_id) do nothing
    returning id into v_expense_id;
  if v_expense_id is null then
    select id into v_expense_id from public.recurring_expenses where transaction_id = p_transaction_id;
  end if;
  -- §1d. Expense-aware merge (Dec 1, 2026): a manually expense-tagged
  -- email row and its bank charge row are the same purchase — fold
  -- them now so the tag lands on the live bank row (the carry in
  -- merge-carry-state.sql re-points this expense record to the kept
  -- row). Best-effort: a merge failure must never fail the tag — the
  -- pending-queue sweep and manual review remain as backstops.
  begin
    perform public.try_auto_merge_email_row(p_transaction_id);
  exception when others then
    null;
  end;
  insert into audit_log (household_id, actor, actor_name, action, detail)
  values (v_row.household_id, auth.uid(), 'admin', 'Transaction tagged as expense',
            v_row.merchant || ' ' || v_row.amount_cents::text || ' cents tagged as a recurring expense ('
            || p_frequency || ')'
            || case when v_row.original_purchase_id is not null
                    then ' (refund link cleared)' else '' end
            || case when p_reason is not null and btrim(p_reason) <> ''
                    then ' — reason: ' || p_reason else ' — no reason given' end || '.');
  return v_expense_id;
end;
$function$;

-- 1c. create_recurring_expense — live body + 'one_time'.
create or replace function public.create_recurring_expense(p_household_id uuid, p_name text, p_amount_cents integer, p_frequency text)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_id uuid;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_name is null or btrim(p_name) = '' then raise exception 'enter a name for this expense'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'enter an amount above $0.00'; end if;
  if p_frequency is null or p_frequency not in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time') then
    raise exception 'invalid frequency: must be weekly, monthly, quarterly, yearly, or one_time';
  end if;
  if not exists (select 1 from household_members
                 where household_id = p_household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only'; end if;
  insert into public.recurring_expenses (household_id, transaction_id, name, amount_cents, frequency)
    values (p_household_id, null, btrim(p_name), p_amount_cents, p_frequency)
    returning id into v_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Expense created',
            btrim(p_name) || ' ' || p_amount_cents::text || ' cents added to recurring expenses.');
  return v_id;
end;
$function$;

-- 1d. update_recurring_expense — live body + 'one_time'.
create or replace function public.update_recurring_expense(p_expense_id uuid, p_name text, p_amount_cents integer, p_frequency text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_row public.recurring_expenses%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_name is null or btrim(p_name) = '' then raise exception 'enter a name for this expense'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'enter an amount above $0.00'; end if;
  if p_frequency is null or p_frequency not in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time') then
    raise exception 'invalid frequency: must be weekly, monthly, quarterly, yearly, or one_time';
  end if;
  select * into v_row from public.recurring_expenses where id = p_expense_id;
  if not found then raise exception 'expense not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_row.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only'; end if;
  update public.recurring_expenses
     set name = btrim(p_name), amount_cents = p_amount_cents, frequency = p_frequency, updated_at = now()
   where id = p_expense_id;
end;
$function$;

-- §2. merchant_rules.expense_frequency ------------------------------------
alter table public.merchant_rules
  add column if not exists expense_frequency text default null;
alter table public.merchant_rules
  drop constraint if exists merchant_rules_expense_frequency_check;
alter table public.merchant_rules
  add constraint merchant_rules_expense_frequency_check
  check (expense_frequency is null
         or expense_frequency in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time'));
comment on column public.merchant_rules.expense_frequency is
  'Frequency a Counts-as -> Expense rule stamps on its RecurringExpense (weekly/monthly/quarterly/yearly/one_time); null = monthly backstop. Only meaningful when fixed_kind = ''expense''.';

-- §3. FIXED-KIND VALIDATION: 'expense' was missing from the RPC lists ---
-- The live table CHECK already allows 'expense'; these three functions
-- were the actual blockers. Live bodies + 'expense' only.
-- 3a. create_merchant_rule 5-arg base (all overloads delegate here).
create or replace function public.create_merchant_rule(p_household_id uuid, p_pattern text, p_match_type text, p_display_name text, p_fixed_kind text)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_id uuid;
  v_key text := public.merchant_rule_key(p_pattern);
  v_display text := public.merchant_rule_key(p_display_name);
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if v_key = '' then raise exception 'pattern must not be empty'; end if;
  if v_display = '' then raise exception 'display name must not be empty'; end if;
  if p_match_type is null or p_match_type not in ('exact', 'includes') then
    raise exception 'match_type must be exact or includes';
  end if;
  if p_fixed_kind is not null and p_fixed_kind not in
    ('charge', 'refund', 'fund_charge', 'payment', 'cashback', 'charity', 'transfer', 'income', 'expense') then
    raise exception 'invalid fixed kind: %', p_fixed_kind;
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  insert into public.merchant_rules
    (household_id, pattern_text, pattern_key, pattern_squash, source_merchant, match_type,
     display_name, fixed_kind, created_by)
  values (p_household_id, btrim(p_pattern), v_key, public.merchant_rule_squash(p_pattern),
          btrim(p_pattern), p_match_type, v_display, p_fixed_kind, auth.uid())
  on conflict (household_id, pattern_key, match_type) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.merchant_rules
     where household_id = p_household_id and pattern_key = v_key and match_type = p_match_type;
  end if;
  perform public.apply_merchant_rule_to_rows(p_household_id, v_id);
  return v_id;
end;
$function$;

-- 3b. update_merchant_rule 5-arg base (all overloads delegate here).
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
  -- on old rows too.
  perform public.apply_merchant_rule_to_rows(v_rule.household_id, p_rule_id);
end;
$function$;

-- 3c. rename_transaction_and_apply_rule — live body + 'expense' only.
-- (The merchant-editor teach path; takes no frequency — the frequency
-- rides on the rule via the 9-arg update, or backstops monthly.)
-- Returns jsonb {renamed_count, rule_id} (owner, Dec 2, 2026 —
-- the editor's follow-up update needs the rule id directly: after
-- the rename changes the row's name, re-finding the rule by name
-- can miss it and silently skip the payment method. Returning the
-- id here makes the follow-up exact). Changing the return type
-- needs a DROP first — CREATE OR REPLACE cannot change it.
drop function if exists public.rename_transaction_and_apply_rule(uuid, text, text, text, text);
create function public.rename_transaction_and_apply_rule(p_transaction_id uuid, p_display_name text, p_fixed_kind text, p_match_type text default 'exact'::text, p_pattern text default null::text)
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
  -- Apply it to every matching row, old included.
  v_count := public.apply_merchant_rule_to_rows(v_txn.household_id, v_rule_id);
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_txn.household_id, auth.uid(), 'admin', 'Merchant renamed',
          'Renamed "' || v_txn.merchant || '" to "' || v_display || '"'
          || case when p_fixed_kind is null then '' else ' (kind ' || p_fixed_kind || ')' end
          || case when v_pattern <> v_txn.merchant then ' (matches "' || v_pattern || '")' else '' end
          || ' — ' || v_count::text || ' row(s) updated, rule applies to new rows too.');
  return jsonb_build_object('renamed_count', v_count, 'rule_id', v_rule_id);
end;
$function$;
revoke execute on function public.rename_transaction_and_apply_rule(uuid, text, text, text, text) from public;
grant execute on function public.rename_transaction_and_apply_rule(uuid, text, text, text, text) to authenticated;

-- §4. 9-ARG OVERLOADS (expense_frequency is the 9th arg) ------------------
-- Same delegation pattern as the 6/7/8-arg overloads, same no-default
-- rule (a DEFAULT NULL here would make every existing call ambiguous
-- in Postgres — see merchant-rule-scope.sql). Callers pass the
-- frequency explicitly (NULL = backstop monthly / clear on update).
-- 4a. Create: delegate to the 8-arg, then set the frequency. The
-- delegated create already ran apply_merchant_rule_to_rows with the
-- frequency still null, so an expense record created by that apply
-- carries the monthly backstop — correct it when THIS call created
-- the record (none existed for the merchant before the call).
create or replace function public.create_merchant_rule(
  p_household_id uuid, p_pattern text, p_match_type text,
  p_display_name text, p_fixed_kind text, p_p2p_method text,
  p_scope_suffixes text[], p_icon_domain text, p_expense_frequency text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_display text;
  v_had_expense boolean;
begin
  if p_expense_frequency is not null and p_expense_frequency not in
    ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time') then
    raise exception 'invalid expense frequency: %', p_expense_frequency;
  end if;
  v_display := public.merchant_rule_key(p_display_name);
  select exists (select 1 from public.recurring_expenses e
                  where e.household_id = p_household_id and e.name = v_display)
    into v_had_expense;
  v_id := public.create_merchant_rule(
    p_household_id, p_pattern, p_match_type, p_display_name, p_fixed_kind,
    p_p2p_method, p_scope_suffixes, p_icon_domain);
  if p_expense_frequency is not null then
    update public.merchant_rules
       set expense_frequency = p_expense_frequency, updated_at = now()
     where id = v_id;
    if not v_had_expense then
      update public.recurring_expenses
         set frequency = p_expense_frequency, updated_at = now()
       where household_id = p_household_id
         and name = v_display
         and frequency = 'monthly';
    end if;
  end if;
  return v_id;
end;
$$;
revoke execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[], text, text) from public;
grant execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[], text, text) to authenticated;

-- 4b. Update: set the frequency FIRST (like the 7-arg scope overload)
-- so the base's re-apply already sees it. NULL clears the frequency
-- (unconditional-assignment convention, same as scope / p2p_method);
-- pass the rule's current expense_frequency to leave it unchanged.
create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text, p_scope_suffixes text[],
  p_icon_domain text, p_expense_frequency text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_expense_frequency is not null and p_expense_frequency not in
    ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time') then
    raise exception 'invalid expense frequency: %', p_expense_frequency;
  end if;
  update public.merchant_rules
     set expense_frequency = p_expense_frequency, updated_at = now()
   where id = p_rule_id;
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern,
    p_p2p_method, p_scope_suffixes, p_icon_domain);
end;
$$;
revoke execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[], text, text) from public;
grant execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[], text, text) to authenticated;

-- §5. apply_merchant_rule_to_rows — expense stamping + one record -------
-- Live body + 'expense' added to the money-out sign guard (SET case
-- AND the WHERE clause, so a money-in row is never stamped expense)
-- + the expense-record step. The dead 'prefix' branch in the matched
-- CTE is verbatim live (match_type CHECK allows only exact/includes)
-- and is left untouched.
create or replace function public.apply_merchant_rule_to_rows(
  p_household_id uuid, p_rule_id uuid)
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
         or public.merchant_rule_squash(t.merchant) = v_rule.pattern_squash)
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

-- §6. ensure_rule_expense_for_transaction — ingest-path helper ----------
-- Called by the Edge Functions (plaid-sync, gmail-poll,
-- ingest-amex-alert) right after inserting a row a rule stamped
-- kind='expense': creates the single RecurringExpense for the
-- merchant when none exists, returns the existing one otherwise.
-- One record per (household, merchant name), linked to the first
-- expense row; frequency from the rule, monthly backstop. Never
-- raises on a bad frequency (sanitised to monthly) — ingest is
-- best-effort and must never fail on this. Service-role only: the
-- Edge Functions call it with the service key.
create or replace function public.ensure_rule_expense_for_transaction(
  p_household_id uuid, p_transaction_id uuid, p_expense_frequency text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tx public.transactions%rowtype;
  v_id uuid;
  v_freq text;
begin
  select * into v_tx from public.transactions where id = p_transaction_id for update;
  if not found then return null; end if;
  if v_tx.household_id <> p_household_id then
    raise exception 'ensure_rule_expense: row belongs to another household';
  end if;
  if v_tx.kind <> 'expense' or v_tx.amount_cents <= 0 or coalesce(v_tx.excluded, false) then
    return null;
  end if;
  select id into v_id from public.recurring_expenses
   where household_id = p_household_id and name = v_tx.merchant
   order by created_at asc limit 1;
  if v_id is not null then return v_id; end if;
  v_freq := case when p_expense_frequency in ('weekly', 'monthly', 'quarterly', 'yearly', 'one_time')
                 then p_expense_frequency else 'monthly' end;
  insert into public.recurring_expenses (household_id, transaction_id, name, amount_cents, frequency)
  values (p_household_id, p_transaction_id, v_tx.merchant, v_tx.amount_cents, v_freq)
  on conflict (transaction_id) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.recurring_expenses where transaction_id = p_transaction_id;
  end if;
  return v_id;
end;
$$;
revoke execute on function public.ensure_rule_expense_for_transaction(uuid, uuid, text) from public;
revoke execute on function public.ensure_rule_expense_for_transaction(uuid, uuid, text) from authenticated;
revoke execute on function public.ensure_rule_expense_for_transaction(uuid, uuid, text) from anon;
grant execute on function public.ensure_rule_expense_for_transaction(uuid, uuid, text) to service_role;
