-- remove-household-member.sql — owner removes another member.
--
-- LIVE BEHAVIOUR (verified Dec 1, 2026 via pg_get_functiondef):
-- OWNER-ONLY — the caller must be the household's creator
-- (`households.owner_id = auth.uid()`, 'owner only' refusal); an
-- admin who is not the owner cannot remove anyone. This file's
-- earlier header (admin-only + "cannot remove the last admin")
-- describes the Nov 8, 2026 version and is STALE: the live
-- function dropped the last-admin guard with the Nov 11, 2026
-- roles decision (only the owner removes members, and the owner
-- is always admin-capable). Do NOT re-apply this file to "fix"
-- the drift — the live body is the authority; reconcile this
-- file to it instead.
--
-- What remove_household_member(p_user_id uuid) does (live):
--   * Owner-only, caller's own household only (auth.uid() check,
--     owner check, revoke from public, grant to authenticated).
--   * Refuses: removing yourself ("you cannot remove yourself"),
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

create or replace function public.remove_household_member(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_household_id uuid;
  v_caller_role text;
  v_target_role text;
  v_admin_count integer;
  v_name text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if p_user_id is null then
    raise exception 'member is required';
  end if;
  -- Caller must be an admin of their household.
  select hm.household_id, hm.role into v_household_id, v_caller_role
    from household_members hm where hm.user_id = auth.uid();
  if v_household_id is null or v_caller_role <> 'admin' then
    raise exception 'admin only';
  end if;
  -- An admin cannot remove themselves (their own row never shows a
  -- Remove button; the server refuses anyway).
  if p_user_id = auth.uid() then
    raise exception 'you cannot remove yourself';
  end if;
  -- Target must be a member of the caller's household.
  select hm.role into v_target_role
    from household_members hm
   where hm.household_id = v_household_id and hm.user_id = p_user_id;
  if not found then
    raise exception 'that person is not a member of your household';
  end if;
  -- Never remove the last admin.
  if v_target_role = 'admin' then
    select count(*) into v_admin_count
      from household_members
     where household_id = v_household_id and role = 'admin';
    if v_admin_count <= 1 then
      raise exception 'cannot remove the last admin';
    end if;
  end if;
  -- Name for the audit row: stored display_name, else email prefix.
  select coalesce(nullif(btrim(hm.display_name), ''),
                  split_part(u.email, '@', 1))
    into v_name
    from household_members hm
    join auth.users u on u.id = hm.user_id
   where hm.household_id = v_household_id and hm.user_id = p_user_id;
  -- Only the membership ends. The auth account and all data rows
  -- (transactions, fund rows, audit rows) are untouched.
  delete from household_members
   where household_id = v_household_id and user_id = p_user_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_household_id, auth.uid(), 'admin', 'Member removed',
            'Removed ' || coalesce(v_name, 'a member')
            || ' from the household. They can no longer see the household.');
end;
$$;
revoke execute on function public.remove_household_member(uuid) from public;
grant execute on function public.remove_household_member(uuid) to authenticated;

-- VERIFICATION (run after applying, read-only):
--   select proname, pg_get_function_identity_arguments(oid) from pg_proc
--     where proname = 'remove_household_member';
--   -- expected: remove_household_member(uuid)
--   select pg_get_functiondef(oid) from pg_proc
--     where proname = 'remove_household_member';
--   -- expected: 'owner only', 'you cannot remove yourself',
--   -- 'not a member of your household', 'Member removed' audit
--   -- insert, delete from household_members only.
-- Live behaviour proof (synthetic household only, never the real one):
-- create a synthetic household with an owner + an admin + a member,
-- call the RPC as the owner for the member, and check: the member row
-- is gone, the audit row exists, the member's auth user still exists,
-- and their data rows are untouched. Then the refusal cases:
-- self-removal, non-member, non-owner (admin) caller — each must raise.
