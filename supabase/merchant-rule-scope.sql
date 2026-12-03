-- Per-account scoping for merchant rules (Dec 1, 2026).
--
-- RECONCILIATION (read before re-applying anything else): the repo's
-- supabase/merchant-rules.sql is OLDER than live and must NOT be
-- re-applied as-is. Live has since gained: source_merchant and
-- p2p_method columns; create/update 6-arg overloads (+ p_p2p_method,
-- delegating to the 5-arg base); a mutable p_pattern on update
-- (5-arg, re-applies the rule); 'includes' match_type (build 34 —
-- the repo file still says 'prefix'); p2p_method stamping in
-- apply_merchant_rule_to_rows. Every function body replaced below
-- is copied from the LIVE definition (pg_get_functiondef, Dec 1,
-- 2026) with ONLY the scope change added, so nothing live is
-- clobbered. The repo's merchant-rules.sql is left untouched.
--
-- CONTRACT (the iOS app builds against this — do not rename):
--   * merchant_rules.scope_suffixes text[] DEFAULT NULL.
--     NULL (or an empty array) = applies to ALL accounts — today's
--     behaviour, nothing changes for the common case. A non-null,
--     non-empty array = only transactions whose card suffix
--     (transactions.card_suffix, last 4) is in the list.
--   * New backward-compatible overloads, following the existing
--     6-arg pattern (delegate to the 6-arg, then set the new field):
--       create_merchant_rule(..., p_p2p_method text,
--                            p_scope_suffixes text[])
--       update_merchant_rule(..., p_p2p_method text,
--                            p_scope_suffixes text[])
--     The 5/6-arg overloads are untouched and keep working.
--     NOTE: the new params carry NO DEFAULT. A DEFAULT NULL here
--     would make every existing call ambiguous in Postgres — a
--     6-arg call matches both the 6-arg overload and the 7-arg
--     with its default, and Postgres refuses with 42725 "function
--     is not unique" (verified live Dec 1, 2026: the first version
--     of this migration HAD the default and broke 6-arg create,
--     2-arg merchant_rule_match and 3-arg merchants_related_for_
--     merge, even fully typed). Callers pass the scope explicitly
--     (NULL = all accounts). The existing 5-arg update's
--     p_pattern DEFAULT NULL is safe only because no 4-arg
--     overload exists.
--   * SCOPE SEMANTICS, everywhere (SQL + canonical.ts):
--     - An unknown suffix ('0000', or no suffix supplied) NEVER
--       matches a scoped rule. A scoped rule can only rename a
--       transaction on a card it was taught for — fail closed.
--     - UPDATE ASSIGNMENT IS UNCONDITIONAL, like fixed_kind and
--       p2p_method before it: passing NULL clears the scope (back
--       to all accounts). To leave the scope unchanged, pass the
--       rule's current scope_suffixes. Same for p_p2p_method.
--     - Narrowing a rule's scope does NOT un-rename rows it already
--       renamed on other cards; apply only renames forward.
--     - A scoped rule still hashes/merges bank+email pairs ONLY
--       when both sides carry a known suffix in the scope (or the
--       rule is unscoped). An email alert with suffix '0000' is
--       never renamed by a scoped rule, so its hash can differ
--       from its bank row's — that pair then relies on the other
--       merge evidence (identical/containment/alias) or review.
--   * rename_transaction_and_apply_rule is unchanged: rules it
--     teaches are unscoped (all accounts), as today.
--   * merchant_rule_match sits in the matching path via
--     merchants_related_for_merge (SQL auto-merge), so it gets a
--     3-arg overload (+ p_card_suffix, no default — see above) and
--     the 2-arg becomes a wrapper passing NULL (scoped rules never
--     match through it); merchants_related_for_merge gets a 5-arg
--     overload (+ p_suffix_a, p_suffix_b, no default) and
--     bank_email_merge_check passes the pair's real suffixes.

-- 0. Drop the defaulted overloads this migration first shipped
-- with (Dec 1, 2026, first apply). CREATE OR REPLACE cannot
-- REMOVE a parameter default (42P13), so the no-default versions
-- below need the old ones dropped first. Dependents first:
-- the 2-arg match wrapper and 3-arg related wrapper go before the
-- functions they call; bank_email_merge_check is NOT dropped (its
-- signature never changes, and try_auto_merge_bank_email calls it
-- on every Plaid insert) — it is recreated by CREATE OR REPLACE
-- in §6. On a fresh database every DROP is a no-op.
drop function if exists public.merchant_rule_match(uuid, text);
drop function if exists public.merchants_related_for_merge(uuid, text, text);
drop function if exists public.merchants_related_for_merge(uuid, text, text, text, text);
drop function if exists public.merchant_rule_match(uuid, text, text);
drop function if exists public.create_merchant_rule(uuid, text, text, text, text, text, text[]);
drop function if exists public.update_merchant_rule(uuid, text, text, text, text, text, text[]);

-- 1. The scope column. Additive only; existing rules are NULL.
alter table public.merchant_rules
  add column if not exists scope_suffixes text[] default null;
comment on column public.merchant_rules.scope_suffixes is
  'Per-account scope: NULL or empty = applies to all accounts; otherwise only transactions whose card_suffix is in the list.';

-- 2. Best matching rule, scope-aware. 3-arg is the implementation
-- (live ''includes'' body + scope filter); the 2-arg is kept as a
-- wrapper passing NULL, so existing callers keep working and scoped
-- rules never match through it (unknown suffix never matches a
-- scoped rule). ORDER BY: match tier, then scope tier (M-P13,
-- Dec 3, 2026 — within one match tier a scoped rule ranks before
-- an unscoped rule; the WHERE clause already guarantees a scoped
-- rule here matches this card, so this only distinguishes scoped
-- vs unscoped), then pattern length, then oldest first.
create or replace function public.merchant_rule_match(
  p_household_id uuid, p_merchant text, p_card_suffix text)
returns table (rule_id uuid, display_name text, fixed_kind text)
language sql
stable
set search_path = public
as $$
  select r.id, r.display_name, r.fixed_kind
    from public.merchant_rules r
   where r.household_id = p_household_id
     and (r.scope_suffixes is null
          or coalesce(cardinality(r.scope_suffixes), 0) = 0
          or (p_card_suffix is not null
              and btrim(p_card_suffix) = any(r.scope_suffixes)))
     and (public.merchant_rule_key(r.pattern_text) = public.merchant_rule_key(p_merchant)
       or (r.match_type = 'includes'
           and strpos(public.merchant_rule_squash(p_merchant),
                      public.merchant_rule_squash(r.pattern_text)) > 0)
       or public.merchant_rule_squash(r.pattern_text) = public.merchant_rule_squash(p_merchant))
   order by
     case when public.merchant_rule_key(r.pattern_text) = public.merchant_rule_key(p_merchant) then 0
          when r.match_type = 'includes'
           and strpos(public.merchant_rule_squash(p_merchant),
                      public.merchant_rule_squash(r.pattern_text)) > 0 then 1
          else 2 end,
     -- Scope tier-break (M-P13, Dec 3, 2026): within one match tier
     -- a scoped rule (non-empty scope_suffixes) ranks before an
     -- unscoped rule (NULL/empty). The WHERE clause above already
     -- guarantees any scoped rule in this result set matches this
     -- card suffix, so this key only distinguishes scoped vs
     -- unscoped — it never lets a scoped rule win on a card
     -- outside its scope.
     case when r.scope_suffixes is null
           or coalesce(cardinality(r.scope_suffixes), 0) = 0 then 1
          else 0 end,
     length(public.merchant_rule_key(r.pattern_text)) desc,
     r.created_at asc
   limit 1
$$;

create or replace function public.merchant_rule_match(
  p_household_id uuid, p_merchant text)
returns table (rule_id uuid, display_name text, fixed_kind text)
language sql
stable
set search_path = public
as $$
  select * from public.merchant_rule_match(p_household_id, p_merchant, null)
$$;

-- 3. Apply ONE rule to every matching row in the household.
-- Live body (incl. the Nov 30 p2p_method stamping) + the scope
-- filter on the matched rows: a scoped rule only renames rows
-- whose card_suffix is in the scope. Grants are unchanged by
-- CREATE OR REPLACE (service_role only, as live).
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

-- 4. Create a rule, 7-arg overload. Delegates to the live 6-arg
-- (which delegates to the 5-arg, admin check included), then sets
-- the scope. Scope entries are trimmed and empties dropped; NULL
-- input leaves the column NULL (all accounts). If a rule with the
-- same (pattern, match_type) already exists, the existing rule's id
-- is returned and its scope is set, mirroring how the 6-arg sets
-- p2p_method on the existing rule.
create or replace function public.create_merchant_rule(
  p_household_id uuid, p_pattern text, p_match_type text,
  p_display_name text, p_fixed_kind text, p_p2p_method text,
  p_scope_suffixes text[])
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_scope text[];
begin
  if p_scope_suffixes is not null then
    v_scope := array(
      select btrim(x) from unnest(p_scope_suffixes) x where btrim(x) <> '');
  end if;
  v_id := public.create_merchant_rule(
    p_household_id, p_pattern, p_match_type, p_display_name, p_fixed_kind, p_p2p_method);
  if p_scope_suffixes is not null then
    update public.merchant_rules
       set scope_suffixes = v_scope, updated_at = now()
     where id = v_id;
  end if;
  return v_id;
end;
$$;
revoke execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[]) from public;
grant execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[]) to authenticated;

-- 5. Update a rule, 7-arg overload. The scope is set FIRST: the
-- 5-arg base re-applies the rule to matching rows, and that
-- re-apply must already see the new scope. The whole call is one
-- transaction, so if the delegated update raises (not found, not
-- admin, pattern conflict), the scope change rolls back with it.
-- NULL scope clears to all accounts (same unconditional-assignment
-- convention as fixed_kind / p2p_method); pass the rule's current
-- scope_suffixes to leave it unchanged.
create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text, p_scope_suffixes text[])
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_scope text[];
begin
  if p_scope_suffixes is not null then
    v_scope := array(
      select btrim(x) from unnest(p_scope_suffixes) x where btrim(x) <> '');
  end if;
  update public.merchant_rules
     set scope_suffixes = v_scope, updated_at = now()
   where id = p_rule_id;
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern, p_p2p_method);
end;
$$;
revoke execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[]) from public;
grant execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[]) to authenticated;

-- 6. SQL auto-merge relatedness, scope-aware. merchants_related_
-- for_merge gains a 5-arg overload (live squash-based body,
-- Nov 25 BP case, + the rule branch now calling the 3-arg match
-- with each side's own suffix); the 3-arg stays as a wrapper
-- passing NULLs. bank_email_merge_check (live body, one line
-- changed) passes the pair's real card suffixes, so a scoped rule
-- only counts as "same display name" evidence for a pair on a
-- card the rule covers. CREATE OR REPLACE preserves the live
-- (default) ACLs on the replaced functions; the new 5-arg overload
-- takes the same default ACL as its 3-arg counterpart.
create or replace function public.merchants_related_for_merge(
  p_household_id uuid, p_merchant_a text, p_merchant_b text,
  p_suffix_a text, p_suffix_b text)
returns boolean
language sql
stable
set search_path = public
as $$
  select
    -- identical (squashed) names
    public.merchant_rule_squash(p_merchant_a) = public.merchant_rule_squash(p_merchant_b)
    -- one contains the other (squashed, min length 2, as in canonical.ts)
    -- Owner Nov 25, 2026 (BP case): "BP" (2 letters) is contained in
    -- "BPFDMSCAT", and with amount + kind + date + card + Email/Bank
    -- all matching, that is strong evidence of the same purchase —
    -- the name is never the sole criterion, so 2 letters suffice.
    or (length(public.merchant_rule_squash(p_merchant_a)) >= 2
        and length(public.merchant_rule_squash(p_merchant_b)) >= 2
        and (position(public.merchant_rule_squash(p_merchant_b) in public.merchant_rule_squash(p_merchant_a)) > 0
             or position(public.merchant_rule_squash(p_merchant_a) in public.merchant_rule_squash(p_merchant_b)) > 0))
    -- confirmed alias pair, either order (squashed)
    or exists (select 1 from public.merchant_aliases a
                where a.household_id = p_household_id
                  and ((public.merchant_rule_squash(a.name_a) = public.merchant_rule_squash(p_merchant_a)
                        and public.merchant_rule_squash(a.name_b) = public.merchant_rule_squash(p_merchant_b))
                       or (public.merchant_rule_squash(a.name_a) = public.merchant_rule_squash(p_merchant_b)
                           and public.merchant_rule_squash(a.name_b) = public.merchant_rule_squash(p_merchant_a))))
    -- both map to the same rule display name (scope-aware: each
    -- side must match under its own card suffix)
    or exists (select 1
                 from public.merchant_rule_match(p_household_id, p_merchant_a, p_suffix_a) ma
                 join public.merchant_rule_match(p_household_id, p_merchant_b, p_suffix_b) mb
                   on ma.display_name = mb.display_name)
$$;

create or replace function public.merchants_related_for_merge(
  p_household_id uuid, p_merchant_a text, p_merchant_b text)
returns boolean
language sql
stable
set search_path = public
as $$
  select public.merchants_related_for_merge(p_household_id, p_merchant_a, p_merchant_b, null, null)
$$;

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
  if v_email.source <> 'amex_alert' then return 'email row is not amex_alert'; end if;
  if v_bank.household_id <> v_email.household_id then return 'different households'; end if;
  if v_bank.amount_cents <> v_email.amount_cents then return 'amount differs'; end if;
  if v_bank.kind <> v_email.kind then return 'kind differs'; end if;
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
