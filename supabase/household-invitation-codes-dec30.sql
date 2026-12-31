-- STAGE household invitation codes (owner, Dec 30, 2026).
--
-- Invite-only, no in-app purchase. The owner (via Muse, through
-- the Supabase Management API SQL route — no public endpoint)
-- generates a single-use code; the person enters it on the Create
-- Household screen. Joining an existing household stays free and
-- unchanged. Email approvals from invite-only-gate-dec30.sql keep
-- working when no code is supplied.
--
-- Codes look like STAGE-XXXX-XXXX-XXXX (unambiguous alphabet: no
-- 0/O, 1/I/L). Only the sha256 hex of the normalized code is
-- stored — normalization uppercases and removes spaces and
-- hyphens, so the code can be typed with or without hyphens, in
-- any case. The plaintext is returned once, at generation.
--
-- Generate (owner request only; see docs/INVITATION_CODES.md):
--   select public.generate_household_invitation_code();
--   select public.generate_household_invitation_code(
--     p_email := 'person@example.com', p_expires_days := 30,
--     p_note := 'who it is for');
-- Revoke:
--   select public.revoke_household_invitation_code('STAGE-....');

begin;

create table if not exists public.household_invitation_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text not null unique,
  email text check (
    email is null
    or (email = lower(btrim(email)) and position('@' in email) > 1)
  ),
  note text,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  used_at timestamptz,
  used_by uuid references auth.users(id) on delete set null,
  used_household_id uuid references public.households(id) on delete set null,
  revoked_at timestamptz
);

alter table public.household_invitation_codes enable row level security;
revoke all on public.household_invitation_codes from public, anon, authenticated;
grant select, insert, update, delete on public.household_invitation_codes to service_role;

-- Normalization + hashing, shared by generate / revoke / create so
-- the three can never drift apart.
create or replace function public._normalize_invitation_code(p_code text)
returns text
language sql
immutable
set search_path = public
as $$
  select regexp_replace(upper(coalesce(p_code, '')), '[\s-]', '', 'g');
$$;
revoke execute on function public._normalize_invitation_code(text)
  from public, anon, authenticated;

create or replace function public._invitation_code_hash(p_code text)
returns text
language sql
immutable
set search_path = public
as $$
  select encode(sha256(public._normalize_invitation_code(p_code)::bytea), 'hex');
$$;
revoke execute on function public._invitation_code_hash(text)
  from public, anon, authenticated;

-- Owner generation: returns the plaintext once, stores only its
-- hash. service_role only (the Management API SQL route runs as
-- the project owner, which is how Muse generates on request).
create or replace function public.generate_household_invitation_code(
  p_email text default null,
  p_expires_days integer default 30,
  p_note text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_days integer := coalesce(p_expires_days, 30);
  v_chars text;
  v_code text;
  v_bytes bytea;
  v_byte integer;
  v_i integer;
  v_attempt integer := 0;
begin
  if v_email is not null and position('@' in v_email) <= 1 then
    raise exception 'That email address is not valid.';
  end if;
  if v_days <= 0 then
    raise exception 'Invitation codes must expire at least 1 day from now.';
  end if;
  loop
    v_attempt := v_attempt + 1;
    if v_attempt > 100 then
      raise exception 'could not generate a unique invitation code after 100 attempts';
    end if;
    -- 12 characters from crypto-random bytes; bytes >= 248 are
    -- rejected so every alphabet character is equally likely
    -- (248 = 31 * 8, the alphabet has 31 characters).
    v_chars := '';
    while length(v_chars) < 12 loop
      v_bytes := extensions.gen_random_bytes(24);
      for v_i in 0..23 loop
        exit when length(v_chars) >= 12;
        v_byte := get_byte(v_bytes, v_i);
        if v_byte < 248 then
          v_chars := v_chars || substr(v_alphabet, (v_byte % 31) + 1, 1);
        end if;
      end loop;
    end loop;
    v_code := 'STAGE-' || substr(v_chars, 1, 4)
              || '-' || substr(v_chars, 5, 4)
              || '-' || substr(v_chars, 9, 4);
    begin
      insert into public.household_invitation_codes
        (code_hash, email, note, expires_at)
      values (
        public._invitation_code_hash(v_code),
        v_email,
        nullif(btrim(coalesce(p_note, '')), ''),
        now() + make_interval(days => v_days)
      );
      return v_code;
    exception when unique_violation then
      -- Astronomically unlikely hash collision; generate another.
    end;
  end loop;
end;
$$;
revoke execute on function public.generate_household_invitation_code(text, integer, text)
  from public, anon, authenticated;
grant execute on function public.generate_household_invitation_code(text, integer, text)
  to service_role;

-- Revoke an unused code. Returns true only when this call revoked
-- it (false: unknown, already used, or already revoked).
create or replace function public.revoke_household_invitation_code(p_code text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  update public.household_invitation_codes
     set revoked_at = now()
   where code_hash = public._invitation_code_hash(p_code)
     and used_at is null
     and revoked_at is null
  returning id into v_id;
  return v_id is not null;
end;
$$;
revoke execute on function public.revoke_household_invitation_code(text)
  from public, anon, authenticated;
grant execute on function public.revoke_household_invitation_code(text)
  to service_role;

-- create_household gains an optional invitation code. The old
-- one-argument function is dropped so build 164's p_name-only call
-- resolves unambiguously to this one (default null code), and the
-- email-approval path keeps working exactly as before.
--
-- If a code is supplied it is validated on its own — a bad code
-- never silently falls back to (or consumes) an email approval,
-- and a failed check never consumes the code. Consumption is in
-- the same transaction as the household insert, under a row lock,
-- so a code can create exactly one household.
drop function if exists public.create_household(text);

create or replace function public.create_household(
  p_name text,
  p_invitation_code text default null
)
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
  v_code text := public._normalize_invitation_code(p_invitation_code);
  v_inv public.household_invitation_codes%rowtype;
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

  if v_code <> '' then
    select * into v_inv
      from public.household_invitation_codes
     where code_hash = public._invitation_code_hash(p_invitation_code)
     for update;
    if not found then
      raise exception 'That invitation code is not valid.';
    end if;
    if v_inv.used_at is not null then
      raise exception 'That invitation code has already been used.';
    end if;
    if v_inv.revoked_at is not null then
      raise exception 'That invitation code is no longer active.';
    end if;
    if v_inv.expires_at <= now() then
      raise exception 'That invitation code has expired.';
    end if;
    if v_inv.email is not null and v_inv.email is distinct from v_email then
      raise exception 'That invitation code was issued for a different email.';
    end if;
  else
    -- No code: atomically consume an unused, unexpired owner
    -- approval for this exact email, as before.
    update public.household_creation_approvals
       set used_at = now(), used_by = auth.uid()
     where email = v_email
       and used_at is null
       and expires_at > now()
    returning email into v_approval_email;
    if v_approval_email is null then
      raise exception 'STAGE is invite-only. Enter an invitation code to create a household.';
    end if;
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

  if v_code <> '' then
    update public.household_invitation_codes
       set used_at = now(),
           used_by = auth.uid(),
           used_household_id = new_id
     where id = v_inv.id
       and used_at is null
       and revoked_at is null
       and expires_at > now();
    if not found then
      raise exception 'That invitation code has already been used.';
    end if;
  end if;

  return new_id;
end;
$function$;
revoke execute on function public.create_household(text, text) from public, anon;
grant execute on function public.create_household(text, text) to authenticated;

commit;
