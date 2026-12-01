-- supabase/merchant-separations.sql
--
-- Merchants redesign (owner, Nov 30, 2026 — "Possibly Same
-- Merchant" Review section): the two small server records the
-- redesign needs, and nothing else.
--
-- 1. `merchant_separations` — a pair of merchant spellings the
--    owner answered "Separate" on. The Review section must never
--    suggest the pair again ("Separate means different, never
--    asked again"). One row per pair, names normalized with
--    `merchant_rule_key` and ordered (name_a < name_b), so the
--    same pair can never be recorded twice in either order.
--
-- 2. `delete_merchant_alias` — removes one recorded alias pair.
--    The edit sheet's "Included spellings" list offers a remove
--    (x) on every alias spelling; deleting the alias row stops
--    future rows with that spelling being treated as the same
--    merchant. Already-renamed rows keep their current name
--    (the server never reverts a rename on rule/alias delete —
--    see `delete_merchant_rule` in merchant-rules.sql).
--
-- The merge itself needs NO new server code: "Same Merchant"
-- re-points the merged spelling's rule at the surviving display
-- name (or creates one) with the existing 6-arg
-- `create_merchant_rule` / `update_merchant_rule`, which
-- re-apply to old rows and catch new rows at ingestion. Aliases
-- are deliberately NOT consulted at ingestion: the stored rows
-- are only "these might be the same" evidence, and treating
-- them as rewrite rules would mis-merge pairs the owner already
-- ruled separate (TOIREMORG vs TOIREMORG CHARITY — two separate
-- $2 gifts, owner Nov 3, 2026).
--
-- No new tables beyond `merchant_separations`; no Edge Function
-- changes; no changes to merchant-rules.sql (which still carries
-- the older 4-arg `update_merchant_rule` — do NOT re-apply it
-- as-is; live is 5-arg + 6-arg).

-- 1. The separations table.
create table if not exists public.merchant_separations (
  household_id uuid not null references public.households(id) on delete cascade,
  name_a text not null,
  name_b text not null,
  decided_by uuid references auth.users(id),
  decided_at timestamptz not null default now(),
  primary key (household_id, name_a, name_b)
);
create index if not exists merchant_separations_household_idx
  on public.merchant_separations (household_id);

alter table public.merchant_separations enable row level security;
drop policy if exists "members read own merchant separations" on public.merchant_separations;
create policy "members read own merchant separations"
  on public.merchant_separations for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.merchant_separations to authenticated;

-- 2. Record a "Separate" answer (admin only). Idempotent: the
-- same pair recorded twice is one row.
create or replace function public.record_merchant_separation(
  p_household_id uuid, p_name_a text, p_name_b text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_a text := public.merchant_rule_key(p_name_a);
  v_b text := public.merchant_rule_key(p_name_b);
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if v_a = '' or v_b = '' then raise exception 'merchant names must not be empty'; end if;
  if v_a = v_b then raise exception 'the two spellings must differ'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_a > v_b then
    insert into public.merchant_separations (household_id, name_a, name_b, decided_by)
      values (p_household_id, v_b, v_a, auth.uid())
      on conflict (household_id, name_a, name_b) do nothing;
  else
    insert into public.merchant_separations (household_id, name_a, name_b, decided_by)
      values (p_household_id, v_a, v_b, auth.uid())
      on conflict (household_id, name_a, name_b) do nothing;
  end if;
end;
$$;
revoke execute on function public.record_merchant_separation(uuid, text, text) from public;
grant execute on function public.record_merchant_separation(uuid, text, text) to authenticated;

-- 3. Delete one alias pair (admin only). Matches the pair in
-- either order and in either stored form: the keyed form
-- (`merchant_rule_key`) and the plain upper/collapsed form the
-- old resolve path stored. No row for the pair is not an error.
create or replace function public.delete_merchant_alias(
  p_household_id uuid, p_name_a text, p_name_b text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_a text := public.merchant_rule_key(p_name_a);
  v_b text := public.merchant_rule_key(p_name_b);
  v_pa text := upper(regexp_replace(btrim(coalesce(p_name_a, '')), '\s+', ' ', 'g'));
  v_pb text := upper(regexp_replace(btrim(coalesce(p_name_b, '')), '\s+', ' ', 'g'));
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  delete from public.merchant_aliases
   where household_id = p_household_id
     and ((name_a = v_a and name_b = v_b)
       or (name_a = v_b and name_b = v_a)
       or (name_a = v_pa and name_b = v_pb)
       or (name_a = v_pb and name_b = v_pa));
end;
$$;
revoke execute on function public.delete_merchant_alias(uuid, text, text) from public;
grant execute on function public.delete_merchant_alias(uuid, text, text) to authenticated;
