-- Teachable P2P method on merchant rules (owner, Nov 30, 2026).
--
-- WHY: the keyword detector (detectP2PMethod in canonical.ts) reads
-- Plaid's tx.name + merchant_name, and Plaid strips the P2P marker
-- from some bank descriptions. Amex Rewards Checking reports a Zelle
-- payment as just "ELLA SELLEI" — the bank's own app shows "Zelle
-- Payment To Ella Sellei ... Bank of America", but Plaid hands us the
-- cleaned name, so no detector can ever know it is Zelle from the
-- bank data alone. The rule is the memory: once a merchant is taught
-- ("ELLA SELLEI is always Zelle"), every future payment from them is
-- stamped at ingest — bank row or email row — even when Plaid strips
-- the word. Keyword detection still wins when the raw name carries
-- the word; the rule is the fallback, never the override.
--
-- WHAT:
--   1. merchant_rules gains p2p_method (same 4 slugs as
--      transactions.p2p_method, same guard).
--   2. apply_merchant_rule_to_rows also stamps p2p_method from the
--      rule onto matching rows — never blanking an existing value
--      when the rule has none.
--   3. The Ella rule + her existing rows (live household).
--
-- The Edge Function side (canonical.ts: MerchantRule gains
-- p2p_method; loadMerchantRules selects it; applyMerchantRuleToMerchant
-- returns it; plaid-sync / gmail-poll / ingest-amex-alert use it as
-- the fallback after keyword detection) ships in the same PR.
-- The app-side entry point ("Mark as Zelle" creating the rule) is a
-- later step; it needs only a p2p_method parameter on the
-- create/update_merchant_rule RPCs.
--
-- ORDER MATTERS: apply this SQL BEFORE the code deploys.
-- loadMerchantRules selects p2p_method; if the column does not exist
-- yet, the select errors and the loader returns [] (best-effort),
-- which would silently disable ALL merchant rules until the column
-- lands. The SQL is backward-compatible: existing code ignores the
-- new column.
--
-- Idempotent: safe to re-run. Apply via the supabase_sql helper or
-- the dashboard SQL editor.
--
-- Verification (after applying):
--   select pattern_key, p2p_method from public.merchant_rules
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and pattern_key = 'ELLA SELLEI';
-- Expect one row: ELLA SELLEI | zelle.
--   select merchant, date, amount_cents, p2p_method from transactions
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and merchant = 'ELLA SELLEI' order by date desc;
-- Expect four rows, all p2p_method = 'zelle'.

-- 1. The column + guard. A bad value is a bug, not data — reject it
-- rather than storing it. Nullable, so name/kind-only rules are
-- unaffected.
alter table public.merchant_rules
  add column if not exists p2p_method text;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'merchant_rules_p2p_method_check'
  ) then
    alter table public.merchant_rules
      add constraint merchant_rules_p2p_method_check
      check (p2p_method is null or p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app'));
  end if;
end $$;

-- 2. Applying a rule to existing rows also stamps the method.
-- A null rule value never blanks a stored marker (coalesce), and a
-- row whose merchant/kind already match still gets stamped when its
-- marker differs (the extra OR in the WHERE).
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
           when v_rule.fixed_kind in ('charge', 'charity', 'fund_charge')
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
           and not (v_rule.fixed_kind in ('charge', 'charity', 'fund_charge') and t.amount_cents <= 0)
           and not (v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income') and t.amount_cents >= 0))
       or (v_rule.p2p_method is not null and t.p2p_method is distinct from v_rule.p2p_method));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- 3. The Ella rule (live household). Pattern and display name are
-- the merchant as stored; the rule teaches only the method. The
-- key/squash are computed by the same functions matching uses, so
-- no hand-computed value can drift.
insert into public.merchant_rules
  (household_id, pattern_text, pattern_key, pattern_squash, match_type,
   display_name, fixed_kind, p2p_method)
values
  ('647d1f23-606f-43af-92e5-1de2f1f34377', 'ELLA SELLEI',
   public.merchant_rule_key('ELLA SELLEI'),
   public.merchant_rule_squash('ELLA SELLEI'),
   'exact', 'ELLA SELLEI', null, 'zelle')
on conflict (household_id, pattern_key, match_type)
do update set p2p_method = excluded.p2p_method, updated_at = now();

-- Stamp her existing rows (Nov 30 $23.00, Nov 28 $30.00,
-- Nov 5 $25.00, Nov 4 $20.00). Future rows are stamped at ingest
-- by the rule; this covers only what already exists.
update public.transactions
   set p2p_method = 'zelle'
 where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
   and merchant = 'ELLA SELLEI'
   and p2p_method is distinct from 'zelle';
