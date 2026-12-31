-- STAGE invite-only gate (owner, Dec 30, 2026).
--
-- App Store build 164 is public. Until a paid subscription exists,
-- nobody may create a NEW household (and therefore nobody new can
-- connect Plaid and cost the owner money) unless the owner has
-- approved that exact email in household_creation_approvals.
--
-- Existing households are grandfathered: plaid_approved = true.
-- Joining an existing household with its invite code is unchanged.
-- Plaid link/exchange/sync also check plaid_approved server-side
-- (defense in depth if a household row ever exists unapproved).
--
-- To approve someone to create a household (owner, SQL editor):
--   insert into public.household_creation_approvals (email)
--   values ('person@example.com')
--   on conflict (email) do update
--     set used_at = null, used_by = null, expires_at = now() + interval '30 days';
-- The approval is single-use and expires after 30 days by default.

begin;

alter table public.households
  add column if not exists plaid_approved boolean not null default false;

-- Grandfather every household that exists at gate time.
update public.households set plaid_approved = true where not plaid_approved;

create table if not exists public.household_creation_approvals (
  email text primary key check (email = lower(btrim(email)) and position('@' in email) > 1),
  approved_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  used_at timestamptz,
  used_by uuid references auth.users(id) on delete set null
);

alter table public.household_creation_approvals enable row level security;
revoke all on public.household_creation_approvals from public, anon, authenticated;
grant select, insert, update, delete on public.household_creation_approvals to service_role;

-- Defense in depth: no unapproved household row can be inserted by
-- any path (RPC, direct API, service role) unless it is explicitly
-- marked approved, which only owner-controlled server code can do
-- (authenticated has no INSERT grant/policy on households).
create or replace function public._enforce_household_approval()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if not coalesce(new.plaid_approved, false) then
    raise exception 'STAGE is invite-only right now. New households need an invitation.';
  end if;
  return new;
end;
$$;
revoke execute on function public._enforce_household_approval() from public, anon, authenticated;

drop trigger if exists households_require_approval on public.households;
create trigger households_require_approval
  before insert on public.households
  for each row execute function public._enforce_household_approval();

-- create_household: live body (verified Dec 30, 2026) plus the
-- approval check/consume. Nothing else changes.
create or replace function public.create_household(p_name text)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  new_id uuid;
  v_name text;
  v_email text;
  v_approval_email text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if exists (select 1 from household_members where user_id = auth.uid()) then
    raise exception 'already in a household';
  end if;
  if p_name is null or btrim(p_name) = '' then
    raise exception 'household name is required';
  end if;
  select lower(btrim(email)) into v_email from auth.users where id = auth.uid();
  -- Atomically consume an unused, unexpired owner approval for
  -- this exact email. No approval = no household, no Plaid cost.
  update public.household_creation_approvals
     set used_at = now(), used_by = auth.uid()
   where email = v_email
     and used_at is null
     and expires_at > now()
  returning email into v_approval_email;
  if v_approval_email is null then
    raise exception 'STAGE is invite-only right now. New households need an invitation.';
  end if;
  v_name := left(trim(p_name), 80);
  insert into households (name, base_allowance_cents, invite_code, owner_id, plaid_approved)
    values (v_name, 37500, generate_invite_code(), auth.uid(), true)
    returning id into new_id;
  insert into household_members (household_id, user_id, role)
    values (new_id, auth.uid(), 'admin');
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (new_id, auth.uid(), 'admin', 'Household created',
            'Created via create_household RPC; creator is admin and owner.');
  return new_id;
end;
$function$;
revoke execute on function public.create_household(text) from public;
grant execute on function public.create_household(text) to authenticated;

commit;

-- Invite-code length fix found by the Dec 30 synthetic probe:
-- the alphabet has 31 characters but the generator indexed 1..32,
-- so ~17% of generated codes came out shorter than 6 characters
-- and join_household_by_code (which requires exactly 6) could
-- never accept them. Index by the real alphabet length, and
-- regenerate the existing unusable short codes (they cannot be
-- joined with today, so no working code changes).
create or replace function public.generate_invite_code()
returns text
language plpgsql
set search_path = public
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text;
  v_attempt integer := 0;
  v_i integer;
begin
  loop
    v_attempt := v_attempt + 1;
    if v_attempt > 100 then
      raise exception 'could not generate a unique invite code after 100 attempts';
    end if;
    v_code := '';
    for v_i in 1..6 loop
      v_code := v_code || substr(v_alphabet, floor(random() * length(v_alphabet))::integer + 1, 1);
    end loop;
    if not exists (select 1 from households where invite_code = v_code) then
      return v_code;
    end if;
  end loop;
end;
$$;
revoke execute on function public.generate_invite_code() from public;

do $$
declare v_row record;
begin
  for v_row in select id from households where invite_code is not null and length(invite_code) <> 6 loop
    update households set invite_code = generate_invite_code() where id = v_row.id;
  end loop;
end;
$$;
