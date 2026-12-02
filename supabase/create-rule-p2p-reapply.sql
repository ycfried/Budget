-- Create-with-P2P re-apply (Dec 2, 2026).
--
-- THE BUG (Dec 2 push audit, adjacent gap — same ordering shape as
-- the PR #146 defect): create_merchant_rule with p_p2p_method
-- stamps NO existing rows. The 6-arg overload delegates to the
-- 5-arg base (which inserts the rule AND applies it to rows) and
-- only THEN sets p2p_method on the rule — the apply already ran
-- while the rule still carried a NULL method, and there is no
-- second re-apply. The 7/8/9-arg overloads funnel through the
-- 6-arg, so create-with-p2p via any of them stamps nothing.
--   PH2 (pre-fix, reproduced): create rule PH2P2PCREATE with
--   p2p_method 'zelle' on a merchant with 2 existing rows ->
--   rule carries 'zelle', both rows keep p2p_method NULL.
--
-- THE FIX (one function — the 6-arg, which is the single point
-- where the method is set; 7/8/9 inherit it by delegation): after
-- setting p2p_method, re-apply the rule to its rows. This mirrors
-- the PR #146 approach for the 6-arg update (there: set the field
-- FIRST, then delegate, so the base's apply sees it). Create
-- cannot set first — insert + apply are one call inside the 5-arg
-- base — so it re-applies after setting instead. The apply only
-- writes rows whose merchant/kind/method actually differs, so
-- already-correct rows are untouched and the second apply is a
-- targeted no-op when nothing changed.
--
-- OLD-DISPLAY CAPTURE (same pattern as PR #146 §4, rename): the
-- re-apply also carries the rule's PRE-CREATE display name, read
-- before the 5-arg base call (NULL when the rule is new). A
-- re-create of an existing rule reuses its id (5-arg base: ON
-- CONFLICT DO NOTHING), and its rows wear the display name, not
-- the bank name — without this, a re-save that CHANGES the method
-- would never reach those rows. Key-equal only, scope-gated, same
-- as the update path.
--
-- SCOPE: only the 6-arg function below changes, copied from the
-- LIVE definition (pg_get_functiondef, Dec 2, 2026) with ONLY the
-- fix. The 5-arg base, the 7/8/9-arg overloads, and the grants
-- (CREATE OR REPLACE preserves them: authenticated=X) are
-- untouched. The 7/8/9-arg overloads' own post-delegation field
-- sets (scope / icon_domain / expense_frequency) keep their
-- existing order — a scoped create still applies unscoped first
-- (pre-existing; a re-apply cannot un-stamp), noted as follow-up,
-- not changed here.
--
-- Idempotent: CREATE OR REPLACE; safe to re-run.
-- Apply live via the supabase_sql helper, then merge.

create or replace function public.create_merchant_rule(p_household_id uuid, p_pattern text, p_match_type text, p_display_name text, p_fixed_kind text, p_p2p_method text)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_id uuid;
  v_old_display text;
begin
  if p_p2p_method is not null and p_p2p_method not in
    ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_p2p_method;
  end if;
  -- The rule's display name BEFORE this create, for the old-display
  -- re-apply below. NULL when the rule is new (nothing wears an old
  -- display yet). Read before the 5-arg base call.
  select display_name into v_old_display from public.merchant_rules
   where household_id = p_household_id
     and pattern_key = public.merchant_rule_key(p_pattern)
     and match_type = p_match_type;
  v_id := public.create_merchant_rule(
    p_household_id, p_pattern, p_match_type, p_display_name, p_fixed_kind);
  if p_p2p_method is not null then
    update public.merchant_rules
       set p2p_method = p_p2p_method, updated_at = now()
     where id = v_id;
    -- Re-apply AFTER the method is set (Dec 2, 2026): the 5-arg
    -- base's apply ran while the rule still carried a NULL method,
    -- so without this second apply no existing row ever got the
    -- method stamped. Rows wearing the rule's previous display
    -- name are re-applied too (v_old_display, PR #146 pattern).
    perform public.apply_merchant_rule_to_rows(p_household_id, v_id, v_old_display);
  end if;
  return v_id;
end;
$function$;
