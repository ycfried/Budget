-- Household Budget — update_fund_shortfall, CANONICAL version (P0-3, Nov 8, 2026;
-- corrected Dec 9, 2026 — see CORRECTION below).
--
-- This is the ONLY file that may be applied live for update_fund_shortfall.
--
-- WHY THIS VERSION (and not the p_ rename):
-- * Parameter name stays `household_id`, exactly as week-close calls it
--   (supabase/functions/week-close/index.ts, named argument
--   { household_id, shortfall_cents }). No caller change, no Edge Function
--   redeploy. The p_ rename file (supabase/DO-NOT-APPLY-...-fix.sql) would
--   break both week-close call sites with a missing-parameter error, mid-run,
--   after closes/releases were already persisted.
-- * Restores the audit_log row and the FOR UPDATE row lock that the live
--   version dropped (a lost shortfall can never again vanish silently;
--   concurrent closes cannot race the shortfall). Those are behaviour
--   changes to name to the owner, not invisible no-ops.
--
-- CORRECTION (Dec 9, 2026 — found while verifying the surplus-destination
-- feature, case (g)): the Nov 8 alias version did NOT fix P0-3. Live was
-- still running the pre-Nov-5 body (`where household_id = household_id`),
-- so the Nov 8 "verified live is the alias version" note was wrong — it
-- was a read-only body-text probe, never a live call. Worse, the alias
-- itself does not fix the ambiguity: `hm.household_id = household_id`
-- still raises 42702, because the UNQUALIFIED right-hand side matches
-- both the parameter and the hm.household_id column. Proven live Dec 9
-- with a scratch function: the alias pattern 42702s; copying both
-- parameters into distinctly-named locals (v_hid, v_shortfall) and using
-- only the locals in every query returns 'ok'. This file now does that.
-- The signature is unchanged, so no caller changes anywhere.
--
-- P2-N13 (Nov 8, 2026): an earlier header called re-applying this
-- file "a safe no-op" — that was inaccurate. Relative to the
-- pre-Nov-5 live body, this canonical version is NOT a no-op: it
-- ADDS the admin check, the FOR UPDATE row lock, and the audit_log
-- insert. DECISION (documented, not silent): the audit_log insert
-- stays FATAL — if it fails, the whole RPC fails and the shortfall
-- update rolls back. The audit row is the accountability record
-- for a money-adjacent write; a shortfall change with no audit
-- trail (a silent loss) is worse than a loud RPC failure, and
-- week-close already treats an update_fund_shortfall failure as a
-- loud 500 via check(), so a failure surfaces instead of
-- vanishing. Making the insert non-fatal (swallowing its error)
-- was considered and rejected for exactly that reason. Do NOT
-- change week-close behaviour silently on the back of this file.
-- STEP 0 (only if re-applying): select pg_get_functiondef(oid) from
-- pg_proc where proname = 'update_fund_shortfall'. STEP 1: apply this
-- file in the SQL editor, in order. STEP 2 (mandatory — the Nov 8
-- miss): CALL it live as an admin and confirm 200; a body-text probe
-- is not verification for this function.
-- NEVER apply supabase/DO-NOT-APPLY-deep-audit-update-fund-shortfall-fix.sql.
-- NEVER re-apply supabase/04-admin-rpcs.sql in full (its §1 Approve
-- function is outdated and would break Approve).
create or replace function public.update_fund_shortfall(household_id uuid, shortfall_cents integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_old integer;
  -- P0-3 correction (Dec 9, 2026): the parameters are copied into
  -- distinctly-named locals and ONLY the locals are used in queries.
  -- A bare `household_id` in any query that has a household_id column
  -- in scope is ambiguous (42702) under variable_conflict=error —
  -- qualifying one side (`hm.household_id = household_id`) does NOT
  -- disambiguate the unqualified other side. Same for
  -- `shortfall_cents` in the audit_log insert. The signature stays
  -- (household_id, shortfall_cents): no caller changes.
  v_hid uuid := household_id;
  v_shortfall integer := shortfall_cents;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if v_shortfall is null or v_shortfall < 0 then raise exception 'shortfall must be non-negative'; end if;
  if not exists (select 1 from household_members hm
                 where hm.household_id = v_hid and hm.user_id = auth.uid() and hm.role = 'admin') then
    raise exception 'admin only';
  end if;
  select fund_shortfall_cents into v_old from households where id = v_hid for update;
  if not found then raise exception 'household not found'; end if;
  update households set fund_shortfall_cents = v_shortfall where id = v_hid;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_hid, auth.uid(), 'admin', 'Fund shortfall updated',
            'Fund shortfall changed from ' || v_old::text || ' cents to ' || v_shortfall::text || ' cents.');
end;
$$;
revoke execute on function public.update_fund_shortfall(uuid, integer) from public;
grant execute on function public.update_fund_shortfall(uuid, integer) to authenticated;
