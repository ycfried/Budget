-- apply_merchant_rule_to_rows: 'not_p2p' guard (Dec 2, 2026).
-- Root cause of the live TOIREMORG/TOIREM merge failure: both rules carry
-- p2p_method='not_p2p' (legal on merchant_rules), and the re-apply stamped it
-- onto matched transaction rows via coalesce(v_rule.p2p_method, t.p2p_method).
-- transactions_p2p_method_check forbids 'not_p2p' on rows, so the UPDATE raised
-- 23514 and the whole merge_merchant_rule_conflict call rolled back -- for BOTH
-- winners, deterministically (the picker default TOIREMORG fails on the "TOIREM"
-- row; TOIREM fails on the TOIREMORG rows). The same bomb was armed on any
-- re-save of the 4 live 'not_p2p' rules (TOIREMORG, TOIREM, TRANSFER TO SAVINGS,
-- YEHOSHUA FRIEDMAN). Fix: only a real payment method (zelle/paypal/venmo/
-- cash_app) is ever stamped onto a row or counted as a p2p change; 'not_p2p'
-- (and NULL) leave the row's stored marker alone.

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
         -- P2P method (Nov 30, 2026): a rule with a real method
         -- stamps it; a rule without one leaves the stored value
         -- alone, so a hand-set marker is never blanked by a rename.
         -- 'not_p2p' is a RULE-level marker only (it says "this
         -- merchant is not a person payment") and must never land on
         -- a row: transactions_p2p_method_check forbids it, so
         -- stamping it raised 23514 and broke every merge / re-save
         -- of a rule carrying it (TOIREMORG / TOIREM, Dec 2, 2026).
         p2p_method = case
           when v_rule.p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app') then v_rule.p2p_method
           else t.p2p_method end
    from matched m
   where t.id = m.id
     and (t.merchant <> v_rule.display_name
       or (v_rule.fixed_kind is not null and t.kind <> v_rule.fixed_kind
           and not (v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense') and t.amount_cents <= 0)
           and not (v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income') and t.amount_cents >= 0))
       or (v_rule.p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app') and t.p2p_method is distinct from v_rule.p2p_method));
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
$function$
