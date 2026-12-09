-- Merchant-rule conflicts (build 140, owner Dec 2, 2026).
--
-- The live case: a TOIREM rule (includes, fixed kind charity) also
-- matches "TOIREMORG", which has its own TOIREMORG rule (exact, no
-- fixed kind). The two rules disagree, and today the app silently
-- picks one (best-match priority). Instead the pair is flagged in
-- Review for a human call — merge them, keep both, or fix one.
-- NOTHING here auto-merges or auto-deletes a rule, ever.
--
-- "Merge" (owner, Dec 2, 2026 — "there should be another option
-- besides for keep both.. like, merge or something"): the human
-- picks ONE rule to keep. The other rule is folded into it — its
-- pattern becomes an extra spelling of the kept rule, the same
-- mechanism as the Nov 30 Same Merchant merge: the folded rule
-- is re-pointed at the winner's display name and fixed kind, so
-- old rows re-apply and new rows match under the winner, and the
-- folded rule's pattern shows in the winner entry's Included
-- spellings (removable later from the editor, which deletes that
-- rule). The folded rule row is NOT deleted: deleting it would
-- stop its pattern matching at all — aliases are deliberately
-- NOT consulted at ingestion, and there is no multi-pattern
-- column on merchant_rules — so deletion would break the merge's
-- own promise that the winner still matches both patterns.
-- The conflict is marked 'merged' (history, never re-flagged),
-- and the merge writes an audit_log entry naming the winner and
-- the folded rule.
--
-- Apply: psql / Supabase SQL editor, once. Idempotent (create if
-- not exists / create or replace). Detection runs from the app on
-- Review load and after a rule save; it only inserts pending rows
-- for pairs that still qualify and clears pending rows whose pair
-- stopped qualifying. A resolved or merged row stays as history
-- even if the rules change again — the human already decided for
-- that pair; re-flagging would nag.
--
-- Live-case check after applying (Proof Household 2 or live):
--   select public.detect_merchant_rule_conflicts('<household-uuid>');
-- must return the TOIREM / TOIREMORG pair once, status pending.
--
-- A1 (Dec 9, 2026, owner-approved): merchant_rule_pair_conflicts
-- is now match-type/scope-aware. It used to flag a pair whenever
-- one squashed pattern was contained in the other and the two
-- disagreed — which flagged pairs that can never both match the
-- same merchant (e.g. two Exact rules "TRANSFER" and "TRANSFER
-- TO SAVINGS", Dec 4, 2026). Now a pair is flagged only when a
-- merchant name exists that BOTH rules match (given their match
-- types) AND their account scopes overlap. The other four
-- functions are unchanged. The pre-A1 pair body is kept in the
-- comment above the new function for the record.

create table if not exists public.merchant_rule_conflicts (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  rule_a_id uuid not null references public.merchant_rules (id) on delete cascade,
  rule_b_id uuid not null references public.merchant_rules (id) on delete cascade,
  reason text not null,
  status text not null default 'pending'
    check (status in ('pending', 'resolved', 'merged')),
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

-- Deployments that already have the table with the old
-- ('pending', 'resolved') check widen it to admit 'merged'.
-- Idempotent: safe to run on a fresh table too (the drop is a
-- no-op when the constraint is already the widened one, because
-- the name is the same and the add re-creates it).
alter table public.merchant_rule_conflicts
  drop constraint if exists merchant_rule_conflicts_status_check;
alter table public.merchant_rule_conflicts
  add constraint merchant_rule_conflicts_status_check
  check (status in ('pending', 'resolved', 'merged'));

-- One pair qualifies when a merchant name exists that BOTH rules
-- match (given their match types) AND their account scopes
-- overlap, AND the rules disagree on display name or fixed kind.
-- Same name + same kind is not a conflict: the two rules agree,
-- so whichever matches first is fine.
--
-- How the runtime matcher decides a match
-- (supabase/functions/_shared/canonical.ts, matchMerchantRule),
-- reduced to pattern_squash: a rule matches a merchant name M iff
-- its scope applies to M's card AND (squash(M) = pattern_squash,
-- or the rule is includes/prefix and squash(M) contains
-- pattern_squash). Tier 0 key equality and tier 2 squash equality
-- both reduce to squash(M) = pattern_squash, and tier 1 is the
-- includes/prefix containment. 'prefix' is the pre-migration match
-- type and is read as 'includes' by the matcher, so it is treated
-- as includes here. So a name matching BOTH rules exists iff:
--   both exact:          the squashes are equal (one name can only
--                        equal one pattern);
--   one exact, one incl: the includes squash is contained in the
--                        exact squash (that exact name is the
--                        witness — e.g. exact TOIREMORG contains
--                        includes TOIREM, but exact TRANSFER does
--                        NOT contain includes
--                        INTERNALTRANSFERCREDITSAVINGS);
--   both incl/prefix:    one squash is contained in the other (a
--                        name containing the longer one contains
--                        both — a name would have to contain two
--                        unrelated patterns to collide otherwise,
--                        which is not a real ambiguity).
-- Scopes overlap iff either rule is unscoped (NULL/empty = all
-- accounts) or the two scope lists share a card suffix, compared
-- by last 4 as ruleScopeApplies does in canonical.ts.
--
-- Pre-A1 body (for the record — pure containment, no match-type
-- or scope awareness):
--   select
--     length(a.pattern_squash) >= 2
--     and length(b.pattern_squash) >= 2
--     and (position(a.pattern_squash in b.pattern_squash) > 0
--          or position(b.pattern_squash in a.pattern_squash) > 0)
--     and (a.display_name is distinct from b.display_name
--          or a.fixed_kind is distinct from b.fixed_kind)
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
    and (a.display_name is distinct from b.display_name
         or a.fixed_kind is distinct from b.fixed_kind)
    and (
      case
        when a.match_type = 'exact' and b.match_type = 'exact'
          then a.pattern_squash = b.pattern_squash
        when a.match_type = 'exact'
          then position(b.pattern_squash in a.pattern_squash) > 0
        when b.match_type = 'exact'
          then position(a.pattern_squash in b.pattern_squash) > 0
        else position(a.pattern_squash in b.pattern_squash) > 0
             or position(b.pattern_squash in a.pattern_squash) > 0
      end
    )
    and (
      coalesce(cardinality(a.scope_suffixes), 0) = 0
      or coalesce(cardinality(b.scope_suffixes), 0) = 0
      or exists (
        select 1
          from unnest(a.scope_suffixes) x
          join unnest(b.scope_suffixes) y
            on right(x, 4) = right(y, 4)
      )
    )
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

-- "Merge" (owner, Dec 2, 2026): the human picked one rule to
-- keep. The other rule is folded into it in one atomic call:
-- re-pointed at the winner's display name and fixed kind via
-- update_merchant_rule (which re-applies the folded rule to old
-- rows, so they wear the winner's name and kind), and the pair
-- is marked 'merged'. The winner's scope, match type, method,
-- icon and expense frequency are untouched, and so are the
-- folded rule's — only its display name and fixed kind change,
-- so its pattern keeps matching the same rows it always did.
-- The folded rule's pattern survives as an extra spelling of
-- the winner's entry (Included spellings in the editor).
create or replace function public.merge_merchant_rule_conflict(
  p_conflict_id uuid, p_winner_rule_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_conflict public.merchant_rule_conflicts%rowtype;
  v_winner public.merchant_rules%rowtype;
  v_loser public.merchant_rules%rowtype;
  v_loser_id uuid;
begin
  select * into v_conflict
    from public.merchant_rule_conflicts
   where id = p_conflict_id;
  if not found then
    raise exception 'conflict not found';
  end if;
  if v_conflict.status <> 'pending' then
    raise exception 'conflict is not pending';
  end if;
  if p_winner_rule_id = v_conflict.rule_a_id then
    v_loser_id := v_conflict.rule_b_id;
  elsif p_winner_rule_id = v_conflict.rule_b_id then
    v_loser_id := v_conflict.rule_a_id;
  else
    raise exception 'winner must be one of the conflicting rules';
  end if;
  select * into v_winner from public.merchant_rules where id = p_winner_rule_id;
  if not found then
    raise exception 'winner rule not found';
  end if;
  select * into v_loser from public.merchant_rules where id = v_loser_id;
  if not found then
    raise exception 'loser rule not found';
  end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_conflict.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- Fold the loser into the winner's entry. Passing the winner's
  -- fixed kind (null included) makes the winner's kind stand for
  -- both patterns; passing null for match type and pattern keeps
  -- the loser's own. update_merchant_rule re-applies the folded
  -- rule to old rows as part of the same call.
  perform public.update_merchant_rule(
    v_loser_id, v_winner.display_name, v_winner.fixed_kind, null, null);
  update public.merchant_rule_conflicts
     set status = 'merged',
         resolved_by = auth.uid(),
         resolved_at = now(),
         updated_at = now()
   where id = p_conflict_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_conflict.household_id, auth.uid(), 'admin', 'Merchant rules merged',
          'Merged rule "' || v_loser.pattern_text || '" into "' || v_winner.pattern_text
          || '" — "' || v_loser.pattern_text || '" now shows as ' || v_winner.display_name || '.');
end;
$$;
revoke execute on function public.merge_merchant_rule_conflict(uuid, uuid) from public;
grant execute on function public.merge_merchant_rule_conflict(uuid, uuid) to authenticated;
