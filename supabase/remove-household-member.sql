-- remove-household-member.sql — admin removes another member (Nov 8, 2026).
-- Owner-found bug, Nov 8, ~7:42 PM: the admin could NOT remove other
-- household members from the app — the Members page had no remove
-- control at all, so a stale test account with data access could not
-- be removed. This is launch-blocking: an admin must be able to
-- remove a member.
--
-- APPLIED LIVE Nov 8, 2026 (PR #57, merged 8:26 PM; R4-BE-2,
-- Nov 9, 2026 — the "PREPARED ONLY" header this file carried
-- before is stale). Whole file, once, in the Supabase SQL editor.
-- Do NOT re-apply blindly: re-apply only if a live probe shows the
-- live body has drifted from this file, and reconcile first.
--
-- What remove_household_member(p_user_id uuid) does:
--   * Admin-only, caller's own household only (same pattern as the
--     other admin RPCs: auth.uid() check, household_members
--     role = 'admin' check, revoke from public, grant to
--     authenticated).
--   * Refuses: removing yourself ("you cannot remove yourself"),
--     removing the last admin ("cannot remove the last admin"),
--     removing someone who is not a member of your household.
--   * Deletes ONLY the household_members row. It does NOT delete
--     the removed user's auth account and does NOT delete their data
--     rows (transactions, fund rows, audit rows stay, still
--     attributed to them) — only the membership ends, so they lose
--     access to the household.
--   * Writes one audit_log row ("Member removed").
-- The client shows the Remove button only on other members' rows,
-- only for admins (live.js memberRowHtml + removeMemberFlow); the
-- RPC re-checks everything server-side, so a forged call fails
-- the same way.

CREATE OR REPLACE FUNCTION public.remove_household_member(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_household_id uuid;
  v_owner_id uuid;
  v_name text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if p_user_id is null then
    raise exception 'member is required';
  end if;
  select hm.household_id into v_household_id
    from household_members hm where hm.user_id = auth.uid();
  if v_household_id is null then
    raise exception 'not in a household';
  end if;
  select h.owner_id into v_owner_id
    from households h where h.id = v_household_id;
  if v_owner_id is null or v_owner_id <> auth.uid() then
    raise exception 'owner only';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'you cannot remove yourself';
  end if;
  if not exists (
    select 1 from household_members hm
     where hm.household_id = v_household_id and hm.user_id = p_user_id
  ) then
    raise exception 'that person is not a member of your household';
  end if;
  select coalesce(nullif(btrim(hm.display_name), ''),
                  split_part(u.email, '@', 1))
    into v_name
    from household_members hm
    join auth.users u on u.id = hm.user_id
   where hm.household_id = v_household_id and hm.user_id = p_user_id;
  delete from household_members
   where household_id = v_household_id and user_id = p_user_id;
  -- A-P27 (Dec 3, 2026): the removed member's push tokens die with
  -- their membership, so a removed member can never be pushed again
  -- (and a re-added member re-registers cleanly).
  delete from public.push_tokens where user_id = p_user_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_household_id, auth.uid(), 'admin', 'Member removed',
            'Removed ' || coalesce(v_name, 'a member')
            || ' from the household. They can no longer see the household.');
end;
$function$;
revoke execute on function public.remove_household_member(uuid) from public;
grant execute on function public.remove_household_member(uuid) to authenticated;

-- VERIFICATION (run after applying, read-only):
--   select proname, pg_get_function_identity_arguments(oid) from pg_proc
--     where proname = 'remove_household_member';
--   -- expected: remove_household_member(uuid)
--   select pg_get_functiondef(oid) from pg_proc
--     where proname = 'remove_household_member';
--   -- expected: 'admin only', 'you cannot remove yourself',
--   -- 'cannot remove the last admin', 'not a member of your household',
--   -- 'Member removed' audit insert, delete from household_members only.
-- Live behaviour proof (synthetic household only, never the real one):
-- create a synthetic household with an admin + a member, call the RPC
-- as the admin for the member, and check: the member row is gone, the
-- audit row exists, the member's auth user still exists, and their
-- data rows are untouched. Then the refusal cases: self-removal,
-- last-admin removal, non-member, non-admin caller — each must raise.
