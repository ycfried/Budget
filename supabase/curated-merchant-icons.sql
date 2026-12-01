-- Curated merchant icons (Dec 1, 2026).
--
-- WHAT IT IS (server half of the merchant-icon feature; the app side
-- reads these tables / calls these RPCs / invokes the edge function):
--   1. curated_merchant_domains — global reference data: famous
--      merchants and their official website domains. The app checks
--      this list (via the icon resolver) so a famous merchant resolves
--      without a URL and without an internet lookup. Extendable by a
--      SQL seed change only — no app release needed.
--   2. merchant_rules.icon_domain — per-rule icon domain, saved from
--      the merchant editor (URL field / picked icon). NULL = no icon
--      domain set. New 8-arg create/update overloads carry it.
--   3. merchant_domain_lookups — cache for the internet lookup in the
--      resolve-merchant-domain edge function: a merchant is looked up
--      ONCE, negatives cached too.
--
-- RECONCILIATION (read before re-applying anything else): the repo's
-- supabase/merchant-rules.sql is OLDER than live and must NOT be
-- re-applied as-is. Live has since gained: source_merchant and
-- p2p_method columns; create/update 6-arg overloads (+ p_p2p_method)
-- and 7-arg overloads (+ p_p2p_method, p_scope_suffixes); a mutable
-- p_pattern on update (5-arg, re-applies the rule). Every function
-- body replaced below is copied from the LIVE definition
-- (pg_get_functiondef, Dec 1, 2026) with ONLY the icon-domain change
-- added, so nothing live is clobbered.
--
-- OVERLOAD SHAPE (why 8-arg, no default — do NOT "simplify" this):
-- A DEFAULT NULL on p_icon_domain on any existing overload would make
-- live calls ambiguous in Postgres (42725 "function is not unique"):
-- a 6-arg call would match both the 6-arg (+ p_p2p_method) overload
-- and the 5-arg base with its defaulted 6th param, and a 7-arg call
-- would match both the 7-arg overload and an 8-arg overload whose
-- 8th param is defaulted. PR #122 proved this live on Dec 1, 2026
-- (its first defaulted version broke 6-arg create, 2-arg
-- merchant_rule_match and 3-arg merchants_related_for_merge). So the
-- icon domain rides NEW 8-arg overloads with NO DEFAULT, following
-- the exact p2p_method / scope_suffixes delegation pattern:
--   create_merchant_rule(..., p_p2p_method, p_scope_suffixes,
--                        p_icon_domain)
--   update_merchant_rule(..., p_p2p_method, p_scope_suffixes,
--                        p_icon_domain)
-- The 5/6/7-arg overloads are untouched and keep working. CALLERS
-- MUST PASS ALL 8 ARGS when they want to set the icon domain
-- (p_p2p_method / p_scope_suffixes included, NULL when unset).
-- UPDATE ASSIGNMENT IS UNCONDITIONAL, like p2p_method and scope
-- before it: passing NULL clears the icon domain. To leave the
-- domain unchanged, pass the rule's current icon_domain.
-- rename_transaction_and_apply_rule is unchanged: rules it teaches
-- carry no icon domain; the domain rides the follow-up
-- update_merchant_rule call, like method/scope already do.
--
-- SAFE TO RE-RUN: CREATE TABLE IF NOT EXISTS / ADD COLUMN IF NOT
-- EXISTS / ON CONFLICT DO NOTHING / CREATE OR REPLACE.
-- APPLY LIVE with: python3
--   ~/workspace/custom-connectors/custom.supabase/bin/supabase_sql.py
--   --file supabase/curated-merchant-icons.sql
-- (then verify: curated row count, icon_domain column, 8-arg RPCs,
-- and the resolve-merchant-domain edge function deploy.)

-- 1. Curated merchant -> domain table (global reference data).
create table if not exists public.curated_merchant_domains (
  keyword text primary key,
  domain text not null,
  note text,
  created_at timestamptz not null default now()
);
alter table public.curated_merchant_domains enable row level security;
drop policy if exists "curated_merchant_domains read" on public.curated_merchant_domains;
create policy "curated_merchant_domains read" on public.curated_merchant_domains for select to authenticated using (true);
-- Writes: service role only (no insert/update/delete policy for authenticated).
grant select on public.curated_merchant_domains to authenticated;

-- 2. Internet-lookup cache table.
create table if not exists public.merchant_domain_lookups (
  merchant_key text primary key,
  domain text,
  status text not null check (status in ('found', 'not_found')),
  looked_up_at timestamptz not null default now(),
  expires_at timestamptz
);
alter table public.merchant_domain_lookups enable row level security;
drop policy if exists "merchant_domain_lookups read" on public.merchant_domain_lookups;
create policy "merchant_domain_lookups read" on public.merchant_domain_lookups for select to authenticated using (true);
-- Writes: service role only (no insert/update/delete policy for authenticated).
grant select on public.merchant_domain_lookups to authenticated;

-- 3. Per-rule icon domain column.
alter table public.merchant_rules add column if not exists icon_domain text;
comment on column public.merchant_rules.icon_domain is
  'Icon domain for this rule (official website host, no scheme, no www). NULL = no icon domain set.';

-- 4. Seed the curated table. keyword is the lowercase match keyword
-- (same style as the app hardcoded map); domain is the official site.
-- EVERY domain below was verified Dec 1, 2026 before shipping:
-- /favicon.ico returns 200 (following redirects, browser UA),
-- except mackenzie-childs.com (no /favicon.ico; real icon is the
-- CDN png in its HTML rel=icon, verified 200), sephora.com (real
-- favicon at /img/ufe/favicon.ico, verified 200) and lidl.com (real
-- icon is the SVG logo in its HTML rel=icon, verified 200), and
-- delta.com (bare host unreachable from the verifier; www.delta.com
-- homepage and /favicon.ico both verified 200).
-- DROPPED, NOT SHIPPED: hilton -> hilton.com (/favicon.ico is 404
-- on both bare and www hosts, and no rel=icon found in the homepage
-- HTML) and planet fitness -> planetfitness.com (site answers 403
-- behind a Cloudflare bot challenge to every check, so no favicon
-- could be verified). Re-add either only after its favicon is
-- verified from a real browser.
insert into public.curated_merchant_domains (keyword, domain) values
  ('mackenzie childs', 'mackenzie-childs.com'),
  ('wayfair', 'wayfair.com'),
  ('etsy', 'etsy.com'),
  ('ebay', 'ebay.com'),
  ('ikea', 'ikea.com'),
  ('williams sonoma', 'williams-sonoma.com'),
  ('pottery barn', 'potterybarn.com'),
  ('west elm', 'westelm.com'),
  ('crate & barrel', 'crateandbarrel.com'),
  ('chewy', 'chewy.com'),
  ('doordash', 'doordash.com'),
  ('grubhub', 'grubhub.com'),
  ('instacart', 'instacart.com'),
  ('airbnb', 'airbnb.com'),
  ('booking', 'booking.com'),
  ('expedia', 'expedia.com'),
  ('delta air', 'delta.com'),
  ('united airlines', 'united.com'),
  ('american airlines', 'aa.com'),
  ('southwest airlines', 'southwest.com'),
  ('marriott', 'marriott.com'),
  ('h&m', 'hm.com'),
  ('zara', 'zara.com'),
  ('nike', 'nike.com'),
  ('sephora', 'sephora.com'),
  ('ulta', 'ulta.com'),
  ('sams club', 'samsclub.com'),
  ('lidl', 'lidl.com'),
  ('bjs', 'bjs.com')
on conflict (keyword) do nothing;

-- 5. New 8-arg overloads carrying p_icon_domain (no default — see
-- the header note). They delegate to the live 7-arg overloads, then
-- set icon_domain unconditionally (NULL clears it, matching the
-- p2p_method / scope_suffixes convention).
create or replace function public.create_merchant_rule(
  p_household_id uuid, p_pattern text, p_match_type text,
  p_display_name text, p_fixed_kind text, p_p2p_method text,
  p_scope_suffixes text[], p_icon_domain text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  v_id := public.create_merchant_rule(
    p_household_id, p_pattern, p_match_type, p_display_name, p_fixed_kind,
    p_p2p_method, p_scope_suffixes);
  update public.merchant_rules
     set icon_domain = p_icon_domain, updated_at = now()
   where id = v_id;
  return v_id;
end;
$$;
revoke execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[], text) from public;
grant execute on function public.create_merchant_rule(uuid, text, text, text, text, text, text[], text) to authenticated;

create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text, p_scope_suffixes text[], p_icon_domain text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.merchant_rules
     set icon_domain = p_icon_domain, updated_at = now()
   where id = p_rule_id;
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern,
    p_p2p_method, p_scope_suffixes);
end;
$$;
revoke execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[], text) from public;
grant execute on function public.update_merchant_rule(uuid, text, text, text, text, text, text[], text) to authenticated;
