-- Split transactions (owner, Dec 1, 2026).
--
-- WHAT: a spending purchase (kind='charge') can be split between
-- Spending, Tzedaka and Exclude (owner, Dec 14, 2026 — third
-- option added; originally Spending/Tzedaka only, Dec 1). The parent bank row stays ONE row — it keeps
-- its full amount and bank identity. The parts are allocations, not
-- new transactions: Plaid sync, dedupe/auto-merge and identical-
-- charge review see one bank row, unchanged.
--
-- SCOPE: destinations are 'spending', 'tzedaka' and 'excluded'
-- (Dec 14, 2026) — still no Savings or event-fund destinations.
-- An 'excluded' part counts NOWHERE: no weekly spending, no
-- Tzedaka given, no fund. The parts still sum exactly to the
-- purchase, so the bank row reconciles. NO income splits: only
-- kind='charge' rows split (a fund_charge is wholly fund-covered,
-- a charity row is already a gift, an expense never counts in week
-- math — splitting any of those between spending and tzedaka would
-- be incoherent, so the RPC refuses them).
--
-- REFUNDS ON A SPLIT CHARGE are NOT proportional and NOT automatic:
-- a refund linked to a split purchase is flagged for review and the
-- user decides which part it comes off. The flag is a trigger on
-- transactions (see §4): it fires whenever a refund row carries an
-- original_purchase_id pointing at a split purchase, so EVERY link
-- path is covered — auto_link_refund, link_refunds_to_purchase,
-- manual link_refund, and restore/reclassify re-links — with no
-- edge-function change. A pending (undecided) review item nets
-- NOTHING yet (held, like the existing excess-held refund rule).
-- A decided item nets per the netting rule in the PR description:
-- destination 'spending' nets in the refund's dated week, up to
-- that week's charges, excess held — exactly like an unlinked
-- refund; destination 'tzedaka' reduces the gift total (app-side:
-- Given is the sum of kind='charity' rows, live.js:921 — the app
-- workstream subtracts decided tzedaka refunds there).
--
-- MATH (compute-week / week-close, engine.mjs): when allocations
-- exist for a transaction, its own single type is IGNORED — each
-- part contributes its amount to its destination. A Tzedaka part
-- counts as a gift exactly like a charity-gift transaction; a
-- Spending part counts against the weekly allowance with the same
-- overspend/debt rules. Unsplit rows behave EXACTLY as today.
--
-- GUARDS (mirroring unlink_refund, refund-linking.sql):
--   * a split cannot be set/cleared/changed while a linked refund
--     already has a posted restoration entry (a posted restoration
--     cannot be undone by re-splitting);
--   * ... or while a linked refund has a held_refunds row (unlinking
--     first would orphan it — P2-N14);
--   * ... or while a DECIDED split-refund review exists for the
--     purchase (the decision stands; the split is locked).
-- Clearing a split deletes its PENDING review items, so the linked
-- refunds go back to normal linked netting. Replacing a split keeps
-- pending items (they reference the purchase, not the parts).
--
-- WHAT THIS FILE DELIBERATELY DOES NOT DO:
--   * No dismiss RPC: the status CHECK allows 'dismissed' for a
--     future dismiss path, but no dismiss action is defined yet —
--     what a dismissed split-refund should net as is undecided.
--   * No app/UI changes (app workstream builds to this contract).
--   * No changes to existing rows or tables' data. Additive only;
--     re-running is safe (IF NOT EXISTS guards; RPCs are
--     CREATE OR REPLACE; the trigger is dropped/recreated).
--
-- Apply via the supabase_sql helper or the dashboard SQL editor.
-- Verify after applying:
--   select table_name from information_schema.tables
--     where table_name in ('split_allocations', 'split_refund_review_items');
--   select proname from pg_proc where proname in
--     ('set_transaction_split', 'get_transaction_split',
--      'decide_split_refund_review');

-- ---------------------------------------------------------------------
-- 1. Split parts for one purchase. One part per destination
-- (unique (transaction_id, destination)); parts sum exactly to the
-- purchase amount (enforced by set_transaction_split, not by a
-- CHECK — a CHECK cannot see the parent row's amount).
-- ---------------------------------------------------------------------
create table if not exists public.split_allocations (
  id uuid primary key default gen_random_uuid(),
  transaction_id uuid not null references public.transactions(id) on delete cascade,
  household_id uuid not null references public.households(id) on delete cascade,
  destination text not null check (destination in ('spending', 'tzedaka', 'excluded')),
  amount_cents integer not null check (amount_cents > 0),
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique (transaction_id, destination)
);
create index if not exists split_allocations_transaction_idx
  on public.split_allocations (transaction_id);
create index if not exists split_allocations_household_idx
  on public.split_allocations (household_id);

alter table public.split_allocations enable row level security;
drop policy if exists "members read own split allocations" on public.split_allocations;
create policy "members read own split allocations"
  on public.split_allocations for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.split_allocations to authenticated;

-- ---------------------------------------------------------------------
-- 2. Refund-review queue for split purchases. One OPEN item per
-- refund (partial unique index); a decided item is the permanent
-- record of where the refund netted. A dismissed status is allowed
-- by the CHECK for a future dismiss path; no dismiss RPC exists yet.
-- ---------------------------------------------------------------------
create table if not exists public.split_refund_review_items (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  refund_transaction_id uuid not null references public.transactions(id) on delete cascade,
  split_transaction_id uuid not null references public.transactions(id) on delete cascade,
  amount_cents integer not null check (amount_cents > 0),
  status text not null default 'pending' check (status in ('pending', 'decided', 'dismissed')),
  decided_destination text check (decided_destination in ('spending', 'tzedaka', 'excluded')),
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists split_refund_review_items_open_unique
  on public.split_refund_review_items (refund_transaction_id) where status = 'pending';
create index if not exists split_refund_review_items_household_idx
  on public.split_refund_review_items (household_id, status, created_at desc);
create index if not exists split_refund_review_items_split_idx
  on public.split_refund_review_items (split_transaction_id, status);

alter table public.split_refund_review_items enable row level security;
drop policy if exists "members read own split refund review items" on public.split_refund_review_items;
create policy "members read own split refund review items"
  on public.split_refund_review_items for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.split_refund_review_items to authenticated;

-- Dec 14, 2026: widen the destination CHECKs on tables created
-- before the Exclude option existed (create-if-not-exists above
-- does not alter them). Idempotent: drop + re-add.
alter table public.split_allocations
  drop constraint if exists split_allocations_destination_check;
alter table public.split_allocations
  add constraint split_allocations_destination_check
  check (destination in ('spending', 'tzedaka', 'excluded'));
alter table public.split_refund_review_items
  drop constraint if exists split_refund_review_items_decided_destination_check;
alter table public.split_refund_review_items
  add constraint split_refund_review_items_decided_destination_check
  check (decided_destination in ('spending', 'tzedaka', 'excluded'));

-- ---------------------------------------------------------------------
-- 3. set_transaction_split(p_transaction_id, p_parts jsonb)
-- returns jsonb — the parts now stored for the transaction
-- ([{destination, amount_cents}], in sort order; [] when cleared).
-- p_parts is a JSON array of {destination, amount_cents}.
-- SECURITY DEFINER with a household-membership check (any household
-- member may split — the contract names membership, not admin).
-- Validates: transaction exists; kind='charge'; not excluded or
-- reversed; no fund allocation; not on an event fund; parts
-- non-empty unless clearing; every amount a positive integer;
-- destinations only 'spending'/'tzedaka'/'excluded', at most one
-- part each;
-- parts sum EXACTLY equals the transaction's amount. Deletes
-- existing allocations, inserts the new ones. Passing an empty
-- array clears the split (and deletes its pending review items,
-- so linked refunds go back to normal linked netting).
-- Refuses when a linked refund already restored a week, holds an
-- amount, or has a decided review for this purchase (see header).
-- Also creates a pending review item for every live refund already
-- linked to this purchase (a refund linked before the split was
-- set stops auto-netting the moment the split exists).
-- ---------------------------------------------------------------------
create or replace function public.set_transaction_split(p_transaction_id uuid, p_parts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tx public.transactions%rowtype;
  v_part jsonb;
  v_dest text;
  v_amt_text text;
  v_amt integer;
  v_sum bigint := 0;
  v_count integer := 0;
  v_seen_spending boolean := false;
  v_seen_tzedaka boolean := false;
  v_seen_excluded boolean := false;
  v_out jsonb;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_parts is null or jsonb_typeof(p_parts) <> 'array' then
    raise exception 'p_parts must be a JSON array of {destination, amount_cents}';
  end if;
  -- Lock the purchase row for the whole call (P2-N9 pattern): the
  -- validation below (linked-refund guards, exact sum) is a
  -- check-then-write, and two concurrent splits must not interleave.
  select * into v_tx from public.transactions where id = p_transaction_id for update;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_tx.household_id and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;
  if v_tx.kind <> 'charge' then raise exception 'only a spending charge can be split'; end if;
  if v_tx.excluded is true or v_tx.state in ('excluded', 'reversed') then
    raise exception 'transaction is excluded or reversed';
  end if;
  if coalesce(v_tx.fund_allocation_cents, 0) > 0 then
    raise exception 'a fund-covered charge cannot be split';
  end if;
  if v_tx.event_fund_id is not null then
    raise exception 'a charge on an event fund cannot be split';
  end if;
  -- Decided reviews lock the split (their decision stands).
  if exists (select 1 from public.split_refund_review_items
             where split_transaction_id = p_transaction_id and status = 'decided') then
    raise exception 'this split has decided refund reviews and cannot be changed';
  end if;
  -- Posted-restoration guard (mirrors unlink_refund): a linked
  -- refund that already restored a week cannot be un-restored by
  -- re-splitting its purchase.
  if exists (select 1 from public.restoration_entries
             where purchase_transaction_id = p_transaction_id) then
    raise exception 'a linked refund already restored a week — the split cannot be changed';
  end if;
  -- Held guard (mirrors unlink_refund P2-N14): a held row for a
  -- linked refund would be orphaned by the change.
  if exists (select 1 from public.held_refunds
             where purchase_transaction_id = p_transaction_id) then
    raise exception 'a linked refund has a held amount — resolve the held refund first';
  end if;

  -- Validate every part before writing anything.
  for v_part in select * from jsonb_array_elements(p_parts) loop
    if jsonb_typeof(v_part) <> 'object' then
      raise exception 'each split part must be an object {destination, amount_cents}';
    end if;
    v_dest := v_part ->> 'destination';
    if v_dest is null or v_dest not in ('spending', 'tzedaka', 'excluded') then
      raise exception 'invalid split destination: % (expected spending, tzedaka or excluded)', coalesce(v_dest, '');
    end if;
    if v_dest = 'spending' then
      if v_seen_spending then raise exception 'duplicate split destination: spending'; end if;
      v_seen_spending := true;
    elsif v_dest = 'tzedaka' then
      if v_seen_tzedaka then raise exception 'duplicate split destination: tzedaka'; end if;
      v_seen_tzedaka := true;
    else
      if v_seen_excluded then raise exception 'duplicate split destination: excluded'; end if;
      v_seen_excluded := true;
    end if;
    v_amt_text := v_part ->> 'amount_cents';
    if v_amt_text is null or v_amt_text !~ '^[0-9]+$' then
      raise exception 'split amount_cents must be a positive integer';
    end if;
    v_amt := v_amt_text::integer;
    if v_amt <= 0 then raise exception 'split amount_cents must be positive'; end if;
    v_sum := v_sum + v_amt;
    v_count := v_count + 1;
  end loop;

  if v_count = 0 then
    -- Clearing: allocations go, pending review items go with them
    -- (their refunds revert to normal linked netting). Decided
    -- items cannot exist here (guard above).
    delete from public.split_allocations where transaction_id = p_transaction_id;
    delete from public.split_refund_review_items
      where split_transaction_id = p_transaction_id and status = 'pending';
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
      values (v_tx.household_id, auth.uid(), 'member', 'Transaction split cleared',
              'Split cleared for ' || coalesce(v_tx.merchant, '') || ' ' || v_tx.amount_cents::text
              || ' cents on ' || v_tx.date::text || '.');
    return '[]'::jsonb;
  end if;

  -- A charge amount is positive; the parts must sum to it exactly.
  if v_sum <> v_tx.amount_cents then
    raise exception 'split parts sum to % cents but the transaction is % cents', v_sum, v_tx.amount_cents;
  end if;

  delete from public.split_allocations where transaction_id = p_transaction_id;
  insert into public.split_allocations (transaction_id, household_id, destination, amount_cents, sort_order)
    select p_transaction_id, v_tx.household_id,
           (p ->> 'destination'),
           ((p ->> 'amount_cents')::integer),
           (ord - 1)
      from jsonb_array_elements(p_parts) with ordinality as e(p, ord)
     order by ord;
  -- Refunds already linked to this purchase stop auto-netting now:
  -- flag each live one for review (on conflict: an open item
  -- already exists — a re-set never duplicates it).
  insert into public.split_refund_review_items
    (household_id, refund_transaction_id, split_transaction_id, amount_cents)
    select v_tx.household_id, r.id, p_transaction_id, abs(r.amount_cents)
      from public.transactions r
     where r.original_purchase_id = p_transaction_id
       and r.kind = 'refund'
       and r.excluded is not true and r.state not in ('excluded', 'reversed')
    on conflict (refund_transaction_id) where status = 'pending' do nothing;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (v_tx.household_id, auth.uid(), 'member', 'Transaction split set',
            'Split set for ' || coalesce(v_tx.merchant, '') || ' ' || v_tx.amount_cents::text
            || ' cents on ' || v_tx.date::text || ' into ' || v_count::text || ' part(s).');
  select coalesce(jsonb_agg(jsonb_build_object('destination', destination, 'amount_cents', amount_cents)
                             order by sort_order), '[]'::jsonb)
    into v_out
    from public.split_allocations where transaction_id = p_transaction_id;
  return v_out;
end;
$$;
revoke execute on function public.set_transaction_split(uuid, jsonb) from public;
grant execute on function public.set_transaction_split(uuid, jsonb) to authenticated;

-- ---------------------------------------------------------------------
-- 4. get_transaction_split(p_transaction_id uuid) returns jsonb —
-- the parts ([{destination, amount_cents}], in sort order; [] when
-- the transaction has no split). Membership-checked; a non-member
-- gets an exception, not an empty answer (empty means "no split").
-- ---------------------------------------------------------------------
create or replace function public.get_transaction_split(p_transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tx public.transactions%rowtype;
  v_out jsonb;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_tx from public.transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_tx.household_id and user_id = auth.uid()) then
    raise exception 'not a household member';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('destination', destination, 'amount_cents', amount_cents)
                             order by sort_order), '[]'::jsonb)
    into v_out
    from public.split_allocations where transaction_id = p_transaction_id;
  return v_out;
end;
$$;
revoke execute on function public.get_transaction_split(uuid) from public;
grant execute on function public.get_transaction_split(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- 5. decide_split_refund_review(p_review_item_id, p_destination)
-- returns void. ADMIN-ONLY (R-P8, Dec 3, 2026 — was member-gated;
-- money decisions follow the app's admin-only pattern), row-locked
-- (P2-B9 pattern), pending-only. Records the decision; the DECIDED
-- refund then nets against the chosen destination in the math (see
-- header netting rule). A decided item is final: no un-decide path.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.decide_split_refund_review(p_review_item_id uuid, p_destination text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_item public.split_refund_review_items%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_destination is null or p_destination not in ('spending', 'tzedaka', 'excluded') then
    raise exception 'invalid destination: % (expected spending, tzedaka or excluded)', coalesce(p_destination, '');
  end if;
  select * into v_item from public.split_refund_review_items where id = p_review_item_id for update;
  if not found then raise exception 'review item not found'; end if;
  if v_item.status <> 'pending' then raise exception 'review item is not pending'; end if;
  -- R-P8 (Dec 3, 2026): deciding a split refund is a money
  -- decision — admin-only, like the other money decisions
  -- (resolve_p2p_review_item, resolve_duplicate_candidate).
  -- Was member-gated only ("not a household member").
  if not exists (select 1 from public.household_members
                 where household_id = v_item.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  update public.split_refund_review_items
     set status = 'decided', decided_destination = p_destination, decided_at = now()
   where id = p_review_item_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (v_item.household_id, auth.uid(), 'admin', 'Split refund review decided',
            'Refund of ' || v_item.amount_cents::text || ' cents decided to come off '
            || p_destination || ' (review item ' || p_review_item_id::text || ').');
end;
$function$;
revoke execute on function public.decide_split_refund_review(uuid, text) from public;
grant execute on function public.decide_split_refund_review(uuid, text) to authenticated;

-- ---------------------------------------------------------------------
-- 6. Refund flagging trigger: whenever a refund row carries an
-- original_purchase_id pointing at a split purchase, create a
-- pending review item INSTEAD of letting the refund auto-apply to
-- any part. Fires on insert or update of any refund row with a
-- link (the link is set by update in every path — auto, reverse,
-- manual, restore/reclassify — so the trigger covers them all
-- with no edge-function change). The partial unique index makes a
-- repeat a no-op. A pending item nets NOTHING until decided.
-- ---------------------------------------------------------------------
create or replace function public._flag_split_refund_on_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if NEW.kind = 'refund' and NEW.original_purchase_id is not null
     and NEW.excluded is not true and NEW.state not in ('excluded', 'reversed')
     and exists (select 1 from public.split_allocations
                 where transaction_id = NEW.original_purchase_id) then
    insert into public.split_refund_review_items
      (household_id, refund_transaction_id, split_transaction_id, amount_cents)
      values (NEW.household_id, NEW.id, NEW.original_purchase_id, abs(NEW.amount_cents))
      on conflict (refund_transaction_id) where status = 'pending' do nothing;
  end if;
  return NEW;
end;
$$;
revoke execute on function public._flag_split_refund_on_link() from public;

drop trigger if exists flag_split_refund_on_link on public.transactions;
create trigger flag_split_refund_on_link
  after insert or update on public.transactions
  for each row execute function public._flag_split_refund_on_link();
