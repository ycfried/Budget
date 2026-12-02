-- Merchant-rule conflicts (build 140, owner Dec 2, 2026).
--
-- The live case: a TOIREM rule (includes, fixed kind charity) also
-- matches "TOIREMORG", which has its own TOIREMORG rule (exact, no
-- fixed kind). The two rules disagree, and today the app silently
-- picks one (best-match priority). Instead the pair is flagged in
-- Review for a human call — merge them, keep both, or fix one.
-- NOTHING here auto-merges or auto-deletes a rule, ever.
--
-- Apply: psql / Supabase SQL editor, once. Idempotent (create if
-- not exists / create or replace). Detection runs from the app on
-- Review load and after a rule save; it only inserts pending rows
-- for pairs that still qualify and clears pending rows whose pair
-- stopped qualifying. A resolved row stays resolved even if the
-- rules change again — the human already decided "keep both" for
-- that pair; re-flagging would nag.
--
-- Live-case check after applying (Proof Household 2 or live):
--   select public.detect_merchant_rule_conflicts('<household-uuid>');
-- must return the TOIREM / TOIREMORG pair once, status pending.

create table if not exists public.merchant_rule_conflicts (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  rule_a_id uuid not null references public.merchant_rules (id) on delete cascade,
  rule_b_id uuid not null references public.merchant_rules (id) on delete cascade,
  reason text not null,
  status text not null default 'pending'
    check (status in ('pending', 'resolved')),
  resolved_by uuid references auth.users (id),
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- Canonical pair order (a < b) so one pair is one row.
  check (rule_a_id < rule_b_id),
  unique (household_id, rule_a_id, rule_b_id)
);
create index if not exists merchant_rule_conflicts_household_idx
  on public.merchant_rule_conflicts (household_id, status);

alter table public.merchant_rule_conflicts enable row level security;
drop policy if exists "members read own rule conflicts" on public.merchant_rule_conflicts;
create policy "members read own rule conflicts"
  on public.merchant_rule_conflicts for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.merchant_rule_conflicts to authenticated;

-- One pair qualifies when the squashed patterns are related — one
-- contains the other, at least 2 characters (the app's squash
-- strips every non-alphanumeric, so "TOIREM" is contained in
-- "TOIREMORG") — AND the rules disagree on display name or fixed
-- kind. Same name + same kind is not a conflict: the two rules
-- agree, so whichever matches first is fine.
create or replace function public.merchant_rule_pair_conflicts(
  a public.merchant_rules, b public.merchant_rules)
returns boolean
language sql
immutable
set search_path = public
as $$
  select
    length(a.pattern_squash) >= 2
    and length(b.pattern_squash) >= 2
    and (position(a.pattern_squash in b.pattern_squash) > 0
         or position(b.pattern_squash in a.pattern_squash) > 0)
    and (a.display_name is distinct from b.display_name
         or a.fixed_kind is distinct from b.fixed_kind)
$$;

create or replace function public.merchant_rule_conflict_reason(
  a public.merchant_rules, b public.merchant_rules)
returns text
language sql
immutable
set search_path = public
as $$
  select 'Rules "' || a.pattern_text || '" and "' || b.pattern_text
    || '" can both match the same merchant but disagree on: '
    || array_to_string(array_remove(array[
        case when a.display_name is distinct from b.display_name
          then 'display name ("' || a.display_name || '" vs "' || b.display_name || '")'
        end,
        case when a.fixed_kind is distinct from b.fixed_kind
          then 'counts as (' || coalesce(a.fixed_kind, 'none') || ' vs ' || coalesce(b.fixed_kind, 'none') || ')'
        end
      ], null), ', ')
$$;

-- Detect + refresh the pending conflicts for one household, and
-- return the pending rows. Member-checked (any household member
-- may run detection — it only flags, it never changes a rule).
create or replace function public.detect_merchant_rule_conflicts(
  p_household_id uuid)
returns setof public.merchant_rule_conflicts
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;

  -- Flag every qualifying pair that has no row yet.
  insert into public.merchant_rule_conflicts
    (household_id, rule_a_id, rule_b_id, reason)
  select p_household_id, a.id, b.id,
         public.merchant_rule_conflict_reason(a, b)
    from public.merchant_rules a
    join public.merchant_rules b
      on b.household_id = a.household_id
     and b.id > a.id
   where a.household_id = p_household_id
     and public.merchant_rule_pair_conflicts(a, b)
  on conflict (household_id, rule_a_id, rule_b_id) do nothing;

  -- Clear pending rows whose pair stopped qualifying (a rule was
  -- edited or deleted so the two no longer overlap or agree now).
  -- Resolved rows are history and stay.
  delete from public.merchant_rule_conflicts c
   where c.household_id = p_household_id
     and c.status = 'pending'
     and not exists (
       select 1
         from public.merchant_rules a
         join public.merchant_rules b
           on b.household_id = a.household_id
          and b.id > a.id
        where a.id = c.rule_a_id
          and b.id = c.rule_b_id
          and public.merchant_rule_pair_conflicts(a, b));

  return query
  select *
    from public.merchant_rule_conflicts
   where household_id = p_household_id
     and status = 'pending'
   order by created_at asc;
end;
$$;

-- "Keep Both" (owner, Dec 2, 2026): the human decided the two
-- rules are both wanted. Admin-only; marks the pair resolved.
create or replace function public.resolve_merchant_rule_conflict(
  p_conflict_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_household_id uuid;
begin
  select household_id into v_household_id
    from public.merchant_rule_conflicts
   where id = p_conflict_id;
  if v_household_id is null then
    raise exception 'conflict not found';
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  update public.merchant_rule_conflicts
     set status = 'resolved',
         resolved_by = auth.uid(),
         resolved_at = now(),
         updated_at = now()
   where id = p_conflict_id;
end;
$$;
