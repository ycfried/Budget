-- merchant-aplpay-readable-names.sql (Dec 20, 2026 — APLPAY /
-- CASH APP*PERSON readable merchant names)
--
-- PURPOSE: SQL half of readableMerchantName in
-- supabase/functions/_shared/canonical.ts. Bank descriptors glue a
-- payment prefix onto the merchant ("APLPAY CHARIDY JEWISLOS
-- ANGELES", "APLPAY 360K FOR YALDBROOKLYN") or a P2P wrapper onto
-- the person ("CASH APP*MOTTI BROOK", "PAYPAL *PERSON",
-- "VENMO *PERSON", "ZELLE TO PERSON"). Ingestion now stores the
-- cleaned name (CHARIDY JEWIS LOS ANGELES / MOTTI BROOK) and
-- stamps the method on transactions.p2p_method from the raw name.
-- merchant_rule_key must strip the same prefixes so a rule taught
-- on either spelling keys identically to a row stored under the
-- other — the TS matcher (matchMerchantRule) and the app mirror
-- (MerchantDisplayName.key) already do.
--
-- SCOPE, deliberately narrower than the TS cleaner: SQL strips
-- prefixes/wrappers only. The concatenated-tail split
-- (YALDBROOKLYN -> YALD BROOKLYN) stays TS/Swift-only; rule
-- matching is squash-based for includes rules, and no live rule
-- pattern carries a concatenated tail, so the split half has no
-- SQL matching consequence. Spelling is never invented anywhere:
-- JEWIS stays JEWIS.
--
-- A bare method name ("CASH APP", "VENMO") never strips: with no
-- person after the *, the method is the merchant, and bare
-- CASH APP stays a different merchant from CASH APP*PERSON
-- (owner ruling, Dec 5, 2026). The regexp requires a non-empty
-- remainder via the lookahead-free construction below: the strip
-- only applies when something follows the wrapper.
--
-- This file does NOT rewrite transactions.merchant for existing
-- rows and does NOT reclassify anything. Existing APLPAY /
-- wrapper rows read cleaned at display time in the app; their
-- kind, amount and dedupe_hash are untouched. CHARIDY is a
-- charity HINT in the app only — no kind moves here.
--
-- APPLY: run once in the SQL editor (or psql) AFTER the server PR
-- merges. Idempotent: re-running replaces the function with the
-- same definition and the pattern_key recompute below only touches
-- rows whose key actually changes (none live at writing: zero
-- APLPAY / SQ / TST / CHARIDY rule patterns in any household,
-- checked read-only Dec 20, 2026).

create or replace function public.merchant_rule_key(p_name text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select regexp_replace(
    regexp_replace(
      regexp_replace(
        regexp_replace(
          regexp_replace(
            upper(btrim(coalesce(p_name, ''))),
            '\s+', ' ', 'g'),
          '^(CASH\s*APP|PAYPAL|VENMO)\s*\*\s*(?=\S)', ''),
        '^ZELLE\s+(TO|FROM)\s+(?=\S)', ''),
      '^(APLPAY|APL\s+PAY|APPLE\s*PAY|SQ\s*\*|TST\s*\*|PYMT\s*\*)[\s*:\-]*(?=\S)', ''),
    '^[^A-Z0-9]+', '')
$function$;

-- merchant_rule_squash derives from merchant_rule_key, so it
-- picks the cleaning up with no change. Recompute stored rule
-- keys/squashes only where the new key differs (expected: no
-- rows today; this keeps a future APLPAY-taught rule consistent
-- if the file is applied after such a rule exists).
update public.merchant_rules
set pattern_key = public.merchant_rule_key(pattern_text),
    pattern_squash = public.merchant_rule_squash(pattern_text)
where pattern_key is distinct from public.merchant_rule_key(pattern_text)
   or pattern_squash is distinct from public.merchant_rule_squash(pattern_text);
